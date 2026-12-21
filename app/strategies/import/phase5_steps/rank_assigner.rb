# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RankAssigner
    #
    # Phase 5 step owning the ranks of the rows while they are staged (individual and relay results):
    # - the rank a staged row takes from the source (.source_rank, the same keys for both kinds) and the rank it is
    #   staged with (.staged_rank: 0 for a row not valid for ranking, whatever the source prints);
    # - the computed ranks of the events whose printed ranks are not ranks within category + gender (the PDF
    #   extraction marks them "ranks": "heat" | "event"): the staged rows of those events are pooled while staging
    #   (#pool!) and ranked by timing at the end of the staging (#assign!), with Recompute::CompetitionRanking.
    # The ranks of every other program are checked after the binding passes by Import::Phase5Steps::ProgramRanks.
    # On a FINA or LEN source (Recompute::International) nothing is computed: the printed positions stay.
    #
    # One instance per Phase 5 build (Import::Phase5Populator#populate_lt4_results!); it shares the populator's
    # stats hash (key :ranks_computed).
    #
    # @author Steve A.
    #
    class RankAssigner
      # Events whose printed ranks are not ranks within category + gender (the PDF extraction marks them "ranks":
      # "heat" (positions in each heat) or "event" (positions across the whole event); their rows carry no 'ranking').
      # Only these events get their ranks computed while staging; the others are checked by ProgramRanks.
      COMPUTED_RANK_SCOPES = %w[heat event].freeze

      # The rank printed by the source for a staged row: [rank (Integer, 0 when missing), non_numeric (true when the
      # printed rank is not a number, e.g. "SQ" or "NP": what it means for the row is Import::ResultOutcome's)].
      # Individual and relay results read the same keys: 'ranking', 'rank', 'position', 'pos'.
      def self.source_rank(result)
        raw_rank = result['ranking'] || result['rank'] || result['position'] || result['pos']
        [raw_rank.to_i, raw_rank.present? && raw_rank.to_s !~ /^\d+$/]
      end

      # The rank a row is staged with: 0 for a row not valid for ranking (disqualified, out of race or without a
      # time: a no-show is not disqualified, Import::ResultOutcome, but has no time), else +printed+.
      def self.staged_rank(printed, disqualified:, out_of_race:, timing_zero: false)
        return 0 if disqualified || timing_zero || ActiveModel::Type::Boolean.new.cast(out_of_race)

        printed.to_i
      end

      # True when the ranks of the staged rows of +event+ are computed (#assign!) instead of taken from the source.
      def self.computed_ranks?(event)
        COMPUTED_RANK_SCOPES.include?(event['ranks'].to_s)
      end

      # == Params:
      # - stats: the populator's stats hash (incremented key: :ranks_computed)
      # - international: true for a FINA or LEN source (#assign! computes nothing)
      def initialize(stats:, international: false)
        @stats = stats
        @international = international
        @rank_pool = {}
      end

      def international? = @international

      # Keeps a staged row of a marked event for #assign! (by table and program key: the program key holds event,
      # category and gender, as resolved for this build). A row of an unmarked event, or a nil record, is ignored.
      # (+_result+: the source row, kept in the signature of the staging steps; the record carries its out_of_race.)
      def pool!(event, record, _result, program_key)
        return unless record && self.class.computed_ranks?(event)

        (@rank_pool[[record.class, program_key]] ||= []) << record
      end

      # Ranks the staged rows of each program of a marked event with Recompute::CompetitionRanking (equal times
      # share a rank, the next rank skips: 1, 1, 3; a disqualified row, a row without a time and an out-of-race row
      # get 0). Runs on every Phase 5 build, so a gender or category resolved later (Phase 3 review) re-ranks the
      # programs. A row shared by two programs (the same import key) is ranked by the last one. Nothing on a FINA or
      # LEN source.
      def assign!
        return if international?

        @rank_pool.each_value do |rows|
          records = rows.uniq(&:id)
          ranks = Recompute::CompetitionRanking.for_rows(records, &:id)
          records.each do |record|
            rank = ranks[record.id]
            record.update_columns(rank:) unless record.rank == rank # rubocop:disable Rails/SkipsModelValidations
            @stats[:ranks_computed] += 1 if rank.positive?
          end
        end
      end
    end
  end
end
