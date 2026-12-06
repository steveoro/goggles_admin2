# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::DbComparison
  #
  # A read-only report "PDF against DB": compares the results of a PDF extraction (an LT4 file written by
  # PdfResults::Extraction, or its parsed Hash) with the results committed in the DB for one meeting, field by field,
  # with every row present on one side only. The PDF is the source of truth: each difference is a candidate
  # correction of the DB, to be reviewed by the operator. Nothing is written anywhere: the DB is read with plain
  # SELECTs inside <tt>ActiveRecord::Base.while_preventing_writes</tt> (DbRows).
  #
  # == Usage
  #   report = PdfResults::DbComparison.call(lt4_path: '/tmp/x/...-res-lt4.json', meeting_id: 20135)
  #   report = PdfResults::DbComparison.call(lt4: parsed_hash, meeting_id: 20135)
  #   report.summary      # counts (see Report)
  #   report.differences  # [{ kind:, type:, field:, event:, gender:, category_pdf:, category_db:, name:, year:, team:,
  #                       #    pdf:, db:, mir_id: | mrr_id:, hint:, details: }, ...]
  #   report.pairs        # [{ type:, event:, ..., mir_id: | mrr_id:, db: {...}, paired_by:, differences: [...] }, ...]
  #   PdfResults::DbComparison::Formatter.call(report, limit: 30) # => text
  #
  # Raises DbComparison::Error for an unreadable LT4 or an unknown meeting.
  #
  # == Pairing (Pairing, Scorers, Names, TeamMap)
  # Rows pair only within the same event code ('100SL'; relays '4X50SL', the DB 'S' / 'M' prefix dropped). The
  # gender and category are no part of the key: the DB splits each event into programs by gender and category, a
  # PDF event may be mixed or print no gender at all.
  #
  # 1. Individual results pair by swimmer identity: the same year of birth (when the PDF prints one) and a name
  #    match, "LAST FIRST" against the DB complete name, "last first" and "first last", accents, case and
  #    punctuation ignored, exact or a prefix either way (FICR cuts names at 20-25 characters, the DB keeps full
  #    names; a prefix must end on a word boundary unless it is at least Names::CUT_LENGTH characters long). Among
  #    several candidates the best score wins: exact name, then the same final time, team, category, gender and
  #    DSQ flag (so two "ROSSI MARIO 1980" of one event pair by time, team and category). Rows without a time (NP,
  #    DSQ) pair the same way, by name + year + event.
  # 2. What names cannot pair is paired by the final time: a PDF row and a DB row left over with the same time,
  #    unique on both sides of the event, genders not in conflict. Such a pair is flagged "paired by time" and
  #    reported as an 'identity' difference.
  # 3. Relays pair by team (the PDF team or relay name against the DB team names, or the DB team most paired
  #    swimmers of that PDF team are filed under: TeamMap), the best score winning (same time, gender, category,
  #    members), then by time as in 2.
  # A row is never used twice: two PDF rows never pair with one DB row. What stays unpaired is listed as only in the
  # PDF / only in the DB.
  #
  # == Fields compared (Checks, ItemChecks)
  # identity, category (program's CategoryType code; not compared without a PDF category), gender, rank (not
  # compared in an LT4 event marked "ranks": "heat" | "event"), timing, disqualified, dsq_notes ('note' kind, only
  # when the PDF row has a note: a DSQ label or a no-show marker), out_of_race (the PDF outcome as Data-Fix stores it,
  # Import::ResultOutcome), standard_points (when both sides have some), team (TeamMap), laps
  # (cumulative time per distance), relay_swimmers (who swam each leg), relay_legs (leg times). The LT4 does not
  # tell a printed category from one the writer computed from the year: both are compared.
  #
  class DbComparison
    # Refusal of an input (unknown meeting, unreadable LT4).
    class Error < StandardError; end

    def self.call(meeting_id:, lt4_path: nil, lt4: nil)
      new(meeting_id:, lt4_path:, lt4:).call
    end

    # +lt4_path+: path of the LT4 file (a Hash is accepted too); +lt4+: the parsed LT4 Hash (wins over the path).
    def initialize(meeting_id:, lt4_path: nil, lt4: nil)
      @meeting_id = meeting_id
      @lt4 = lt4 || (lt4_path if lt4_path.is_a?(Hash))
      @lt4_path = lt4_path unless lt4_path.is_a?(Hash)
    end

    def call
      lt4 = read_lt4
      db = DbRows.new(@meeting_id)
      pdf = PdfRows.new(lt4)
      individual = Pairing.call(pdf.individuals, db.individuals, Scorers.method(:individual))
      team_map = TeamMap.new(individual.pairs)
      relays = Pairing.call(pdf.relays, db.relays, Scorers::Relay.new(team_map))
      tally = Tally.new
      checks = Checks.new(tally, team_map)
      (individual.pairs + relays.pairs).each { |pair| checks.call(pair) }
      Report.build(meeting: db.meeting, lt4:, pdf:, individual:, relays:, tally:)
    end

    private

    def read_lt4
      data = @lt4 || parse_file
      raise Error, 'the LT4 has no events' unless data.is_a?(Hash) && data['events'].is_a?(Array)

      data
    end

    def parse_file
      raise Error, 'no LT4 given (lt4_path: or lt4:)' if @lt4_path.blank?
      raise Error, "LT4 file not found: #{@lt4_path}" unless File.file?(@lt4_path)

      JSON.parse(File.read(@lt4_path))
    rescue JSON::ParserError => e
      raise Error, "unreadable LT4 #{@lt4_path}: #{e.message.truncate(120)}"
    end
  end
end
