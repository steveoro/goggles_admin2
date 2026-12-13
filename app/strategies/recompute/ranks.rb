# frozen_string_literal: true

module Recompute
  #
  # = Recompute::Ranks
  #
  # Builds the SQL script that fixes the ranks of the MIRs and MRRs of a whole Season or of a single Meeting with the
  # one rank rule (Recompute::CompetitionRanking: the results valid for ranking ranked by time, equal times sharing a
  # rank and the next rank skipped; rank 0 for a disqualified, out-of-race or timeless result): one UPDATE per row whose
  # rank changes, wrapped in a single transaction (Merge::Badge.start_transaction_log / end_transaction_log). Never
  # writes: the caller runs or registers the script ('recompute:ranks' rake task, 'ranks.recompute' maintenance
  # operation).
  #
  # The rows to change come from Recompute::WrongRanks, the SQL query of the Data health check 'results.ranks' (one
  # query per table for the whole season, only the wrong rows returned): the fix touches exactly the rows the check
  # finds, and a season takes seconds. Every meeting with programs gets a comment line, in meeting id order, with its
  # MIR / MRR counts and its number of rank updates; its UPDATEs follow, grouped by program (program id order), each
  # program's rows in rank order (equal ranks by id), then the rows set to rank 0 (by id). Each UPDATE comment carries
  # the program, the time and the rank it replaces ('was NULL' for a NULL rank).
  #
  # Extracted from lib/tasks/recompute.rake (phase 11), then rebuilt on WrongRanks (it loaded every result as a full
  # record: 35 minutes for season 182). The progress lines (one per meeting) are printed by the callers from the events
  # yielded by #call, never by this class.
  #
  # == Usage
  #   ranker = Recompute::Ranks.new(meeting: meeting).call
  #   ranker.sql_log              # => Array of SQL lines (header, UPDATEs, COMMIT)
  #   ranker.updates_by_meeting   # => { meeting_id => UPDATE count }, every meeting listed (0 included)
  #
  #   ranker.call do |event, payload|   # :meeting (description), :meeting_done (Meeting)
  #     ...
  #   end
  #
  class Ranks
    attr_reader :season, :meeting, :sql_log, :updates_by_meeting

    # == Params
    # - season: GogglesDb::Season (has priority over the meeting, as in the rake task);
    # - meeting: GogglesDb::Meeting, used only without a season.
    def initialize(season: nil, meeting: nil)
      @meeting = season.present? ? nil : meeting
      @season = season.presence || @meeting&.season
      raise(ArgumentError, 'A Season or a Meeting is required') if @season.nil?

      @sql_log = []
      @updates_by_meeting = {}
    end

    # The meetings processed: the single meeting, or every season meeting having programs (by id).
    def meetings
      @meetings ||= if meeting.present?
                      [meeting]
                    else
                      with_programs = GogglesDb::Meeting.unscoped.joins(:meeting_programs).where(season_id: season.id).select(:id)
                      GogglesDb::Meeting.unscoped.where(id: with_programs).order(:id).to_a
                    end
    end

    # Builds #sql_log; yields the progress events when a block is given. Returns self.
    def call
      wrong_by_meeting = WrongRanks.call(season_id: season.id, meeting_id: meeting&.id).group_by { |row| row['meeting_id'] }
      counts = WrongRanks::TABLES.transform_values { |table| result_counts(table) }
      @sql_log = start_lines
      @updates_by_meeting = {}
      meetings.each_with_index do |row, index|
        wrong = wrong_by_meeting.fetch(row.id, [])
        description = description_of(row, index, counts, wrong.size)
        yield(:meeting, description) if block_given?
        log_meeting(row, description, wrong)
        yield(:meeting_done, row) if block_given?
      end
      @sql_log += Merge::Badge.end_transaction_log
      self
    end

    # Total number of UPDATE statements.
    def updates_count = @updates_by_meeting.values.sum

    private

    # The transaction start and the season header.
    def start_lines
      Merge::Badge.start_transaction_log.dup + ["--\r\n-- *** Recompute ranks: season #{season.id}, #{meetings.size} meeting(s) ***\r\n--\r\n"]
    end

    # The comment line of a meeting, then the UPDATEs of its +wrong+ rows.
    def log_meeting(row, description, wrong)
      @sql_log << "-- #{description}"
      @sql_log.concat(in_log_order(wrong).map { |wrong_row| update_line(wrong_row) })
      @updates_by_meeting[row.id] = wrong.size
    end

    # The progress line and SQL comment of a meeting: position, id, name, result counts, rank updates.
    def description_of(row, index, counts, updates)
      "Meeting #{index + 1}/#{meetings.size}, ID #{row.id} '#{row.description}', " \
        "MIRs: #{counts['mir'].fetch(row.id, 0)}, MRRs: #{counts['mrr'].fetch(row.id, 0)}, rank updates: #{updates}"
    end

    # { meeting_id => number of rows of +table+ } for the meetings processed (the joins of WrongRanks).
    def result_counts(table)
      sql = GogglesDb::Meeting.sanitize_sql_array(
        ["SELECT m.id AS meeting_id, COUNT(*) AS total FROM #{table} r #{Health::ResultChecks::Base::PROGRAM_JOINS} " \
         'WHERE m.id IN (?) GROUP BY m.id', meetings.map(&:id)]
      )
      GogglesDb::Meeting.connection.select_all(sql).to_a.to_h { |row| [row['meeting_id'].to_i, row['total'].to_i] }
    end

    # The wrong rows of a meeting by program id; in a program, the rows ranked (by rank, equal ranks by id), then the
    # rows set to rank 0 (by id).
    def in_log_order(rows)
      rows.sort_by { |row| [row['meeting_program_id'], row['expected'].positive? ? 0 : 1, row['expected'], row['id']] }
    end

    def update_line(row)
      "UPDATE #{WrongRanks::TABLES.fetch(row['type'])} SET updated_at=NOW(), rank=#{row['expected']} WHERE id = #{row['id']}; " \
        "-- MPrg: #{row['meeting_program_id']}, #{timing_of(row)}, was #{row['current_rank'].nil? ? 'NULL' : row['current_rank']}"
    end

    # The time as TimingManageable#to_timing prints it.
    def timing_of(row)
      minutes = row['minutes']
      ::Timing.new(hundredths: row['hundredths'], seconds: row['seconds'], minutes: minutes % 60, hours: 60 * (minutes / 60), days: 0).to_s
    end
  end
end
