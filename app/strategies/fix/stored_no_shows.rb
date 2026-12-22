# frozen_string_literal: true

module Fix
  #
  # = Fix::StoredNoShows
  #
  # Finds the no-shows that the older imports stored as disqualified, in some meetings, and builds the UPDATEs that
  # clear their flag (a no-show is now stored with disqualified = false, rank 0, no time and the printed marker kept in
  # disqualification_notes). Never writes: the caller ('results.no_show_unflag' maintenance operation) runs or
  # registers the script.
  #
  # == Which rows
  # The individual (MIR) and relay (MRR) results flagged disqualified, without a time (minutes, seconds and hundredths
  # all zero or NULL), whose disqualification_notes says "did not start" (.note_outcome == 'DNS') and which carry no
  # disqualification code. Every other flagged timeless row is left as it is, with its reason (SKIP_REASONS):
  # - 'has_code': a no-show note on a row with a disqualification code (the code and the note disagree);
  # - 'retired': a retired note ('DNF': "Ritirato", "RIT", ...);
  # - 'other_notes': any other note (disqualified, false start, free text, ...);
  # - 'no_note': an empty note (nothing tells a no-show from a disqualification).
  #
  # == The script lines
  # Per meeting (by id) a comment line, then one UPDATE per table, note and IDS_PER_STATEMENT ids: disqualified = 0,
  # rank = 0 (the one rank rule: a timeless result has rank 0), updated_at = NOW(); nothing else. Each UPDATE names its
  # ids AND repeats the whole condition, so a replay changes nothing that is not still a flagged timeless no-show
  # without code. No transaction wrapper (the caller adds it).
  #
  # == Usage
  #   scan = Fix::StoredNoShows.new(meetings: season.meetings).call
  #   scan.to_unflag      # => Array of Fix::StoredNoShows::Row
  #   scan.left_flagged   # => { 'has_code' => [Row, ...], 'retired' => [...], 'other_notes' => [...], 'no_note' => [...] }
  #   scan.statements     # => Array of SQL lines
  #
  class StoredNoShows
    # The tables, in script order.
    TABLES = { 'individual' => 'GogglesDb::MeetingIndividualResult', 'relay' => 'GogglesDb::MeetingRelayResult' }.freeze

    # Cut-short no-show markers stored in disqualification_notes that PdfResults::Tokens.status does not read as 'DNS'
    # (same normalized form: upcased, without dots nor spaces). "Non part": "Non partito" cut at the column width.
    EXTRA_DNS_RE = /\A(?:NONPART)\z/

    # Why a flagged timeless row is left as it is.
    SKIP_REASONS = %w[has_code retired other_notes no_note].freeze

    IDS_PER_STATEMENT = 100

    # A flagged timeless result: table ('individual' | 'relay'), id, rank, note, disqualification code id, meeting id.
    Row = Data.define(:table, :id, :rank, :note, :code_id, :meeting_id)

    # The canonical outcome of a stored note ('DNS', 'DNF', 'DSQ', 'NC') or nil (empty or anything else): the note
    # without its leading and trailing punctuation and spaces, read by PdfResults::Tokens.status (which then ignores
    # case, dots and spaces), else 'DNS' for the EXTRA_DNS_RE spellings.
    def self.note_outcome(note)
      key = note.to_s.strip.sub(/\A[[:punct:][:space:]]+/, '').sub(/[[:punct:][:space:]]+\z/, '')
      return if key.empty?

      PdfResults::Tokens.status(key) || (EXTRA_DNS_RE.match?(key.upcase.gsub(/[.\s]/, '')) ? 'DNS' : nil)
    end

    # True when +note+ says "did not start" (see .note_outcome).
    def self.no_show_note?(note) = note_outcome(note) == 'DNS'

    # (0.20.54) A result stored as did not start, whatever its flag: no time (+minutes+, +seconds+ and +hundredths+
    # all zero or NULL) and a no-show +note+. A relay that did not start has no swimmers by nature: the checks of the
    # relays without swimmers leave it out (Health::ResultChecks::RelaysWithoutSwimmers, DataFix::CommitRehearsal::Checks).
    def self.timeless_no_show?(minutes, seconds, hundredths, note) = [minutes, seconds, hundredths].all? { |value| value.to_i.zero? } && no_show_note?(note)

    # +table+ ('individual' | 'relay') => its model class.
    def self.klass_of(table) = TABLES.fetch(table).constantize

    # After #call: the meetings scanned (by id), every flagged timeless row of them, the rows to unflag and the rows left
    # as they are ({ reason => rows } for every SKIP_REASONS member, empty Arrays included).
    attr_reader :meetings_by_id, :rows, :to_unflag, :left_flagged

    # == Params
    # - meetings: the GogglesDb::Meeting rows to scan (Array or relation).
    def initialize(meetings:)
      @meetings_by_id = meetings.to_a.sort_by(&:id).index_by(&:id)
      @rows = []
      @to_unflag = []
      @left_flagged = SKIP_REASONS.index_with { [] }
    end

    # Reads and sorts out the flagged timeless rows of the meetings. Returns self.
    def call
      @rows = TABLES.keys.flat_map { |table| flagged_timeless_rows(table) }
      @to_unflag, kept = @rows.partition { |row| reason_for(row) == :convert }
      groups = kept.group_by { |row| reason_for(row).to_s }
      @left_flagged = SKIP_REASONS.index_with { |reason| groups.fetch(reason, []) }
      self
    end

    # :convert, or the skip reason of +row+ (a SKIP_REASONS member, as a Symbol).
    def reason_for(row)
      return :no_note if row.note.to_s.strip.empty?

      case self.class.note_outcome(row.note)
      when 'DNS' then row.code_id.nil? ? :convert : :has_code
      when 'DNF' then :retired
      else :other_notes
      end
    end

    # Description of a scanned meeting (one line).
    def meeting_text(meeting_id) = meetings_by_id[meeting_id]&.description.to_s.squish

    # The script lines of #to_unflag (see the class comment).
    def statements
      to_unflag.group_by(&:meeting_id).sort.flat_map do |meeting_id, list|
        counts = TABLES.keys.index_with { |table| list.count { |row| row.table == table } }
        header = "-- Meeting #{meeting_id} '#{meeting_text(meeting_id)}': #{counts['individual']} individual, #{counts['relay']} relay"
        [header, *TABLES.keys.flat_map { |table| table_statements(table, list.select { |row| row.table == table }) }]
      end
    end

    private

    # The rows of +table+ flagged disqualified and without a time, in the meetings scanned (by id).
    def flagged_timeless_rows(table)
      klass = self.class.klass_of(table)
      name = klass.table_name
      klass.unscoped.joins(meeting_program: { meeting_event: :meeting_session })
           .where(meeting_sessions: { meeting_id: meetings_by_id.keys }, disqualified: true)
           .where("COALESCE(#{name}.minutes, 0) = 0 AND COALESCE(#{name}.seconds, 0) = 0 AND COALESCE(#{name}.hundredths, 0) = 0")
           .order(:id)
           .pluck(:id, :rank, :disqualification_notes, :disqualification_code_type_id, 'meeting_sessions.meeting_id')
           .map { |id, rank, note, code_id, meeting_id| Row.new(table:, id:, rank:, note:, code_id:, meeting_id:) }
    end

    # The UPDATEs of the rows of one table in one meeting: per note (sorted), ids chunked.
    def table_statements(table, rows)
      rows.group_by(&:note).sort_by { |note, _group| note.to_s }.flat_map do |note, group|
        group.map(&:id).sort.each_slice(IDS_PER_STATEMENT).map { |ids| update_statement(table, ids, note) }
      end
    end

    # One UPDATE: the ids AND the whole condition (idempotent, safe to replay).
    def update_statement(table, ids, note)
      klass = self.class.klass_of(table)
      connection = klass.connection
      "UPDATE #{connection.quote_table_name(klass.table_name)} SET `disqualified` = 0, `rank` = 0, `updated_at` = NOW() " \
        "WHERE `id` IN (#{ids.join(', ')}) AND `disqualified` = 1 " \
        'AND COALESCE(`minutes`, 0) = 0 AND COALESCE(`seconds`, 0) = 0 AND COALESCE(`hundredths`, 0) = 0 ' \
        "AND `disqualification_code_type_id` IS NULL AND `disqualification_notes` = #{connection.quote(note)};"
    end
  end
end
