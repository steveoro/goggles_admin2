# frozen_string_literal: true

module Health
  module ResultChecks
    #
    # = Health::ResultChecks::Ranks ('results.ranks')
    #
    # Ranks that break the one rank rule (Recompute::CompetitionRanking), individual and relay results alike:
    # (a) a result NOT valid for ranking (disqualified, out of race or without a time) with a rank above 0;
    # (b) a result valid for ranking whose rank is not the competition ranking of its time in its program (equal times
    #     share a rank, the next rank is skipped), rank 0 included.
    # The rule is expressed in SQL (window function RANK() over the valid rows of each program) so that a season is
    # read in one query per table, with only the wrong rows returned.
    #
    # Row payload: 'meeting_id', 'description', 'invalid_with_rank' (count), 'invalid_ids' / 'wrong_ranks' (first
    # MAX_ITEMS_IN_PAYLOAD: 'type' mir|mrr, 'id', 'rank', 'expected', 'meeting_program_id'), 'wrong_rank_results' (count),
    # 'wrong_rank_programs' (count of programs) and 'program_ids' (first ones).
    #
    class Ranks < Base
      TABLES = { 'mir' => 'meeting_individual_results', 'mrr' => 'meeting_relay_results' }.freeze
      private_constant :TABLES

      def rows
        wrong = TABLES.flat_map { |type, table| wrong_rows(type, table) }
        by_meeting = wrong.group_by { |row| row['meeting_id'] }
        descriptions = descriptions_of(by_meeting.keys)
        by_meeting.sort.map do |mid, list|
          invalid, off = list.partition { |row| row['expected'].to_i.zero? }
          Row.new(meeting_id: mid, description: descriptions[mid], count: list.size, severity: invalid.empty? ? 'warning' : 'error',
                  payload: payload_for(mid, descriptions[mid], invalid, off),
                  extra_args: { invalid: invalid.size, wrong: off.size })
        end
      end

      private

      # The results whose rank differs from the expected one (rank 0 for a result not valid for ranking):
      # [{ 'meeting_id', 'id', 'type', 'meeting_program_id', 'rank', 'expected' }].
      def wrong_rows(type, table)
        select_all(<<~SQL.squish)
          SELECT * FROM (
            SELECT m.id AS meeting_id, r.id, '#{type}' AS type, r.meeting_program_id, COALESCE(r.`rank`, 0) AS current_rank,
                   CASE WHEN #{valid_sql} THEN RANK() OVER (PARTITION BY r.meeting_program_id, #{valid_sql} ORDER BY #{total_sql}) ELSE 0 END AS expected
            FROM #{table} r #{Base::PROGRAM_JOINS}
            WHERE #{meeting_condition}
          ) ranked
          WHERE ranked.current_rank <> ranked.expected
          ORDER BY meeting_id, id
        SQL
      end

      # SQL condition: the result (alias +r+) is valid for ranking (not disqualified, not out of race, with a time).
      def valid_sql
        "(COALESCE(r.disqualified, 0) = 0 AND COALESCE(r.out_of_race, 0) = 0 AND #{total_sql} > 0)"
      end

      def payload_for(mid, description, invalid, off)
        { 'meeting_id' => mid, 'description' => description,
          'invalid_with_rank' => invalid.size, 'invalid_ids' => invalid.first(MAX_ITEMS_IN_PAYLOAD).map { |row| item_of(row) },
          'wrong_rank_results' => off.size, 'wrong_ranks' => off.first(MAX_ITEMS_IN_PAYLOAD).map { |row| item_of(row) },
          'wrong_rank_programs' => off.pluck('meeting_program_id').uniq.size,
          'program_ids' => off.pluck('meeting_program_id').uniq.first(MAX_ITEMS_IN_PAYLOAD) }
      end

      def item_of(row)
        row.slice('type', 'id', 'meeting_program_id', 'expected').merge('rank' => row['current_rank'])
      end
    end
  end
end
