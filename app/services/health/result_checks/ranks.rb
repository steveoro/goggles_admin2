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
    # A NULL rank counts as wrong. The rows come from Recompute::WrongRanks (the rule in SQL: one query per table for
    # a whole season, only the wrong rows returned), the query the recompute that fixes these findings uses too
    # (Recompute::Ranks, 'ranks.recompute').
    #
    # On a FINA or LEN season a meeting with (b) only is an info finding, 'finding_international' ("kept as they are"):
    # their ranks are the official places among every nation; (a) stays an error. Payload 'international' => code.
    #
    # Row payload: 'meeting_id', 'description', 'invalid_with_rank' (count), 'invalid_ids' / 'wrong_ranks' (first
    # MAX_ITEMS_IN_PAYLOAD: 'type' mir|mrr, 'id', 'rank', 'expected', 'meeting_program_id'), 'wrong_rank_results' (count),
    # 'wrong_rank_programs' (count of programs) and 'program_ids' (first ones).
    #
    class Ranks < Base
      def rows
        wrong = Recompute::WrongRanks.call(season_id:, meeting_id:)
        by_meeting = wrong.group_by { |row| row['meeting_id'] }
        descriptions = descriptions_of(by_meeting.keys)
        by_meeting.sort.map do |mid, list|
          invalid, off = list.partition { |row| row['expected'].to_i.zero? }
          row_for(mid, descriptions[mid], list.size, invalid, off)
        end
      end

      private

      # On a FINA/LEN season (Recompute::International) a meeting with gaps only is an info finding: the ranks are the
      # official places among every nation (only the Italian swimmers imported), kept as they are. A ranked invalid
      # result stays an error.
      def row_for(mid, description, count, invalid, off)
        payload = payload_for(mid, description, invalid, off)
        payload['international'] = federation if federation
        kept = federation && invalid.empty?
        Row.new(meeting_id: mid, description:, count:, severity: severity_of(invalid, kept), payload:,
                extra_args: { invalid: invalid.size, wrong: off.size }.merge(kept ? { federation: } : {}),
                title_key: kept ? 'finding_international' : 'finding')
      end

      def severity_of(invalid, kept)
        return 'error' if invalid.any?

        kept ? 'info' : 'warning'
      end

      def federation
        return @federation if defined?(@federation)

        @federation = Recompute::International.federation_code(season_id)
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
