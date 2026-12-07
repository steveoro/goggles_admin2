# frozen_string_literal: true

module Fix
  #
  # = Fix::EmptyPrograms
  #
  # Finds the empty meeting programs of some meetings and builds the DELETEs that remove them. Never writes: the
  # caller ('programs.sweep' maintenance operation) runs or registers the script.
  #
  # == Which programs
  # A program is empty when no individual result, relay result or entry points to it (the rule of the
  # 'results.empty_programs' health check, Health::ResultChecks::EmptyPrograms): usually what is left of a program
  # whose results were moved to another category or gender, or deleted, by a commit made before the Data-Fix commit
  # swept the programs it empties (Import::Committers::ProgramSweeper, 0.10.123). An empty program is deleted unless
  # (KEEP_REASONS, first match):
  # - 'laps': laps still point to it (their result is in another program: to check by hand);
  # - 'staged': a Data-Fix staging row points to it, whatever its source file (an import in progress may use it);
  # - 'no_results': its meeting holds no individual or relay result at all (a meeting structure waiting for them).
  # The meeting events are left alone, even one that loses its last program.
  #
  # == The script lines
  # Per meeting (by id) a comment line, then one DELETE per program (by id): Import::Committers::ProgramSweeper.delete_sql,
  # the statement the Data-Fix commit writes, with one NOT EXISTS per table that references a program, so a replay on
  # a DB where a reference appeared meanwhile leaves that program alone. No transaction wrapper (the caller adds it).
  #
  # == Usage
  #   Fix::EmptyPrograms.season_ids  # => [122, 132, ...] (the seasons holding empty programs)
  #   scan = Fix::EmptyPrograms.new(meetings: season.meetings).call
  #   scan.to_delete   # => Array of Fix::EmptyPrograms::Row
  #   scan.kept        # => { 'laps' => [Row, ...], 'staged' => [...], 'no_results' => [...] }
  #   scan.statements  # => Array of SQL lines
  #
  class EmptyPrograms
    # Why an empty program is kept, in the order they are checked.
    KEEP_REASONS = %w[laps staged no_results].freeze

    # The SQL condition of an empty program (alias mp).
    EMPTY_CONDITION = <<~SQL.squish.freeze
      NOT EXISTS (SELECT 1 FROM meeting_individual_results r WHERE r.meeting_program_id = mp.id)
      AND NOT EXISTS (SELECT 1 FROM meeting_relay_results r WHERE r.meeting_program_id = mp.id)
      AND NOT EXISTS (SELECT 1 FROM meeting_entries e WHERE e.meeting_program_id = mp.id)
    SQL

    # The ids of the seasons holding empty programs, ascending (one query over every program; the programs kept by
    # #call are not told apart).
    def self.season_ids
      GogglesDb::MeetingProgram.connection.select_values(<<~SQL.squish).map(&:to_i)
        SELECT DISTINCT m.season_id FROM meeting_programs mp
        INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
        INNER JOIN meeting_sessions ms ON ms.id = me.meeting_session_id
        INNER JOIN meetings m ON m.id = ms.meeting_id
        WHERE #{EMPTY_CONDITION}
        ORDER BY m.season_id
      SQL
    end

    # An empty program: id, meeting id, session order and the codes of its event, category and gender.
    Row = Data.define(:id, :meeting_id, :session_order, :event, :category, :gender) do
      # "100DO U20 M"
      def text = [event, category, gender].compact.join(' ')
    end

    # After #call: the meetings scanned (by id), their empty programs, the ones to delete and the ones kept
    # ({ reason => rows } for every KEEP_REASONS member, empty Arrays included).
    attr_reader :meetings_by_id, :rows, :to_delete, :kept

    # == Params
    # - meetings: the GogglesDb::Meeting rows to scan (Array or relation).
    def initialize(meetings:)
      @meetings_by_id = meetings.to_a.sort_by(&:id).index_by(&:id)
      @rows = []
      @to_delete = []
      @kept = KEEP_REASONS.index_with { [] }
    end

    # Reads and sorts out the empty programs of the meetings. Returns self.
    def call
      @rows = meetings_by_id.empty? ? [] : empty_rows
      reasons = keep_reasons
      @to_delete, kept_rows = rows.partition { |row| reasons[row.id].nil? }
      groups = kept_rows.group_by { |row| reasons[row.id] }
      @kept = KEEP_REASONS.index_with { |reason| groups.fetch(reason, []) }
      self
    end

    # Description of a scanned meeting (one line).
    def meeting_text(meeting_id) = meetings_by_id[meeting_id]&.description.to_s.squish

    # The script lines of #to_delete (see the class comment).
    def statements
      to_delete.group_by(&:meeting_id).sort.flat_map do |meeting_id, list|
        ["-- Meeting #{meeting_id} '#{meeting_text(meeting_id)}': #{list.size} empty programs",
         *list.map { |row| Import::Committers::ProgramSweeper.delete_sql(row.id) }]
      end
    end

    private

    def select_all(sql, *binds)
      GogglesDb::MeetingProgram.connection.select_all(GogglesDb::MeetingProgram.sanitize_sql_array([sql, *binds])).to_a
    end

    # The empty programs of the meetings scanned, by meeting and program id.
    def empty_rows
      select_all(<<~SQL.squish, meetings_by_id.keys).map { |row| Row.new(**row.symbolize_keys) }
        SELECT mp.id, ms.meeting_id, ms.session_order, et.code AS event, ct.code AS category, gt.code AS gender
        FROM meeting_programs mp
        INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
        INNER JOIN meeting_sessions ms ON ms.id = me.meeting_session_id
        LEFT JOIN event_types et ON et.id = me.event_type_id
        LEFT JOIN category_types ct ON ct.id = mp.category_type_id
        LEFT JOIN gender_types gt ON gt.id = mp.gender_type_id
        WHERE ms.meeting_id IN (?) AND #{EMPTY_CONDITION}
        ORDER BY ms.meeting_id, mp.id
      SQL
    end

    # { program id => keep reason } of the empty programs to keep (see KEEP_REASONS).
    def keep_reasons
      return {} if rows.empty?

      ids = rows.map(&:id)
      reasons = referencing(%w[laps], ids).index_with('laps')
      referencing(Import::Committers::ProgramSweeper::STAGING_TABLES, ids).each { |id| reasons[id] ||= 'staged' }
      without_results.each { |row| reasons[row.id] ||= 'no_results' }
      reasons
    end

    # The empty programs whose meeting holds no individual or relay result.
    def without_results
      with_results = meetings_with_results(rows.map(&:meeting_id).uniq)
      rows.reject { |row| with_results.include?(row.meeting_id) }
    end

    # The ids among +ids+ that a row of +tables+ points to.
    def referencing(tables, ids)
      tables.flat_map do |table|
        select_all("SELECT DISTINCT meeting_program_id AS id FROM `#{table}` WHERE meeting_program_id IN (?)", ids).pluck('id')
      end.uniq
    end

    # The ids among +meeting_ids+ of the meetings holding at least one individual or relay result.
    def meetings_with_results(meeting_ids)
      %w[meeting_individual_results meeting_relay_results].flat_map do |table|
        select_all(<<~SQL.squish, meeting_ids).pluck('meeting_id')
          SELECT DISTINCT ms.meeting_id FROM `#{table}` r
          INNER JOIN meeting_programs mp ON mp.id = r.meeting_program_id
          INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
          INNER JOIN meeting_sessions ms ON ms.id = me.meeting_session_id
          WHERE ms.meeting_id IN (?)
        SQL
      end.to_set
    end
  end
end
