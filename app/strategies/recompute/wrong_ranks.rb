# frozen_string_literal: true

module Recompute
  #
  # = Recompute::WrongRanks
  #
  # The MIRs and MRRs of a Season (or of one Meeting of it) whose stored rank breaks the one rank rule, with the rank
  # the rule expects. The rule is the one of Recompute::CompetitionRanking: a result is valid for ranking when it is not
  # disqualified, not out of race and has a time (minutes * 6000 + seconds * 100 + hundredths above 0; a NULL flag or
  # time part counts as 0, as in Ruby); a valid result gets the competition ranking of its time among the valid results
  # of its program (equal times share a rank, the next rank is skipped), any other result gets rank 0. A NULL stored
  # rank is always wrong.
  #
  # The rule is expressed here in SQL (window function RANK() over the valid rows of each program), so a whole season
  # is read in one query per table and only the wrong rows come back. spec/strategies/recompute/wrong_ranks_spec.rb
  # keeps it equal to CompetitionRanking (the Ruby rule, used by Phase 5 on staged rows).
  #
  # Callers: the Data health check 'results.ranks' (Health::ResultChecks::Ranks) and the recompute that fixes its
  # findings (Recompute::Ranks: 'ranks.recompute' operation, 'recompute:ranks' rake task). Read-only.
  #
  # == Usage
  #   Recompute::WrongRanks.call(season_id: 192)                  # => the whole season
  #   Recompute::WrongRanks.call(season_id: 192, meeting_id: 18211)
  #
  # Each row (String keys): 'meeting_id', 'id', 'type' ('mir' | 'mrr'), 'meeting_program_id', 'current_rank' (nil for
  # NULL), 'expected', 'minutes', 'seconds', 'hundredths'. The MIRs come first, then the MRRs, each by meeting id and id.
  #
  class WrongRanks
    TABLES = { 'mir' => 'meeting_individual_results', 'mrr' => 'meeting_relay_results' }.freeze

    # SQL expression: total time of a result alias +r+ in hundredths (a NULL part counts as 0, as in Ruby).
    TOTAL_SQL = '(COALESCE(r.minutes, 0) * 6000 + COALESCE(r.seconds, 0) * 100 + COALESCE(r.hundredths, 0))'

    # SQL condition: the result (alias +r+) is valid for ranking (not disqualified, not out of race, with a time).
    VALID_SQL = "(COALESCE(r.disqualified, 0) = 0 AND COALESCE(r.out_of_race, 0) = 0 AND #{TOTAL_SQL} > 0)".freeze

    INTEGER_KEYS = %w[meeting_id id meeting_program_id expected minutes seconds hundredths].freeze
    private_constant :TOTAL_SQL, :VALID_SQL, :INTEGER_KEYS

    def self.call(season_id:, meeting_id: nil)
      new(season_id:, meeting_id:).call
    end

    def initialize(season_id:, meeting_id: nil)
      @season_id = season_id
      @meeting_id = meeting_id
    end

    def call
      TABLES.flat_map { |type, table| wrong_rows(type, table) }
    end

    private

    def wrong_rows(type, table)
      sql = <<~SQL.squish
        SELECT * FROM (
          SELECT m.id AS meeting_id, r.id, '#{type}' AS type, r.meeting_program_id, r.`rank` AS current_rank,
                 CASE WHEN #{VALID_SQL} THEN RANK() OVER (PARTITION BY r.meeting_program_id, #{VALID_SQL} ORDER BY #{TOTAL_SQL}) ELSE 0 END AS expected,
                 r.minutes, r.seconds, r.hundredths
          FROM #{table} r #{Health::ResultChecks::Base::PROGRAM_JOINS}
          WHERE #{meeting_condition}
        ) ranked
        WHERE ranked.current_rank IS NULL OR ranked.current_rank <> ranked.expected
        ORDER BY meeting_id, id
      SQL
      GogglesDb::Meeting.connection.select_all(sql).to_a.map { |row| cast(row) }
    end

    # SQL condition (alias +m+ of the meetings table) limiting the rows to the season, or to one meeting of it.
    def meeting_condition
      condition = GogglesDb::Meeting.sanitize_sql_array(['m.season_id = ?', @season_id])
      @meeting_id ? "#{condition} AND #{GogglesDb::Meeting.sanitize_sql_array(['m.id = ?', @meeting_id])}" : condition
    end

    def cast(row)
      INTEGER_KEYS.each { |key| row[key] = row[key].to_i }
      row['current_rank'] = row['current_rank']&.to_i
      row
    end
  end
end
