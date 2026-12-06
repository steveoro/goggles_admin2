# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RankAssigner
    #
    # Phase 5 step owning the ranks of the staged rows (individual and relay results):
    # - the rank a staged row takes from the source (.source_rank);
    # - the computed ranks of the events whose printed ranks are not ranks within category + gender (the PDF
    #   extraction marks them "ranks": "heat" | "event"): the staged rows of those events are pooled while staging
    #   (#pool!) and ranked by timing at the end of the build (#assign!).
    #
    # One instance per Phase 5 build (Import::Phase5Populator#populate_lt4_results!); it shares the populator's
    # stats hash (key :ranks_computed).
    #
    # @author Steve A.
    #
    class RankAssigner
      # Events whose printed ranks are not ranks within category + gender (the PDF extraction marks them "ranks":
      # "heat" (positions in each heat) or "event" (positions across the whole event); their rows carry no 'ranking').
      # Only these events get computed ranks: every other source keeps its printed ranks.
      COMPUTED_RANK_SCOPES = %w[heat event].freeze

      # The rank printed by the source for a staged row: [rank (Integer, 0 when missing), non_numeric (true when the
      # printed rank is not a number, e.g. "SQ": the row is then staged as disqualified)].
      # An individual result reads 'ranking', 'rank', 'position', 'pos'; a relay result 'ranking', 'rank', 'pos'
      # (no 'position').
      def self.source_rank(result, relay: false) # rubocop:disable Metrics/PerceivedComplexity
        raw_rank = if relay
                     result['ranking'] || result['rank'] || result['pos']
                   else
                     result['ranking'] || result['rank'] || result['position'] || result['pos']
                   end
        [raw_rank.to_i, raw_rank.present? && raw_rank.to_s !~ /^\d+$/]
      end

      # True when the ranks of the staged rows of +event+ are computed (#assign!) instead of taken from the source.
      def self.computed_ranks?(event)
        COMPUTED_RANK_SCOPES.include?(event['ranks'].to_s)
      end

      # == Params:
      # - stats: the populator's stats hash (incremented key: :ranks_computed)
      def initialize(stats:)
        @stats = stats
        @rank_pool = {}
      end

      # Keeps a staged row of a marked event for #assign! (by table and program key: the program key holds event,
      # category and gender, as resolved for this build). A row of an unmarked event, or a nil record, is ignored.
      def pool!(event, record, result, program_key)
        return unless record && self.class.computed_ranks?(event)

        (@rank_pool[[record.class, program_key]] ||= []) << [record, ActiveModel::Type::Boolean.new.cast(result['out_of_race'])]
      end

      # Ranks the staged rows of each program of a marked event by timing: competition ranking (equal times share a
      # rank, the next rank skips: 1, 1, 3); a disqualified row, a row without a time and an out-of-race row get 0.
      # Runs on every Phase 5 build, so a gender or category resolved later (Phase 3 review) re-ranks the programs.
      # A row shared by two programs (the same import key) is ranked by the last one.
      def assign! # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        @rank_pool.each_value do |rows|
          totals = rows.uniq { |record, _| record.id }.map do |record, out_of_race|
            total = (record.minutes.to_i * 6000) + (record.seconds.to_i * 100) + record.hundredths.to_i
            [record, record.disqualified || out_of_race || !total.positive? ? nil : total]
          end
          ranked = totals.filter_map(&:last).sort
          totals.each do |record, total|
            rank = total ? ranked.bsearch_index { |time| time >= total } + 1 : 0
            record.update_columns(rank:) unless record.rank == rank # rubocop:disable Rails/SkipsModelValidations
            @stats[:ranks_computed] += 1 if total
          end
        end
      end
    end
  end
end
