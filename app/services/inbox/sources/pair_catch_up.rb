# frozen_string_literal: true

module Inbox
  module Sources
    #
    # = Inbox::Sources::PairCatchUp
    #
    # (0.20.53) One item per year pair holding waiting sources in 'results.new/<season>' of the seasons other than the
    # board season => "Open on the board" (the board page of the pair, whose button runs its catch-up). Waiting: the
    # sources holding results, not committed (SeasonBoard::CatchUp::SeasonScan#candidates) and not stopped as already
    # in the DB (a re-import, done by hand), plus the structure-only reviews whose results wait on disk (#switches).
    # Detail: "N waiting · X ready to commit · Y need review" (decisions of the operator only: Facts#plain_review?; the
    # zero parts left out). Reads the season folders on disk, the ops DB (SeasonBoard::PipelineIndex) and the seasons
    # table only, each season once per render (Inbox::Context#memo, shared with DataFixSessions through .covers?).
    #
    # Without a board season (none in the seasons table) it lists and covers nothing.
    #
    # Key: 'pair_catch_up:<year>' (the championship year of the pair, SeasonBoard::YearPairs).
    #
    class PairCatchUp < Inbox::Source
      SEASON_FOLDER = /\A\d+\z/

      # True when the pair item counts the source: a waiting source of a season other than the board season.
      def self.covers?(source_path, season_id, context)
        id = season_id.to_i
        return false if context.season.nil? || id.zero? || id == context.season.id

        new.waiting_bases(id, context).include?(Ops::PipelineSource.base_for(source_path))
      end

      # (none without a board season: no board pair to tell apart)
      def items(context)
        return [] unless context.season

        by_year(context).map { |year, candidates| pair_item(year, candidates) }
      end

      # The Set of the bases of the waiting sources of the season (empty for a season not in the seasons table).
      def waiting_bases(season_id, context)
        context.memo([:pair_catch_up_bases, season_id]) do
          GogglesDb::Season.unscoped.exists?(id: season_id) ? waiting(season_id, context).to_set { |candidate| candidate.source.base } : Set.new
        end
      end

      private

      # [[year, candidates]], newest year first, pairs without waiting sources left out.
      def by_year(context)
        grouped = other_seasons(context).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(id, year), acc|
          acc[year.to_i].concat(waiting(id, context))
        end
        grouped.reject { |_year, candidates| candidates.empty? }.sort_by { |year, _candidates| -year }
      end

      # [[season_id, championship year]] of the season folders other than the board season's.
      def other_seasons(context)
        ids = folder_ids(context.data_dir) - [context.season.id]
        return [] if ids.empty?

        GogglesDb::Season.unscoped.where(id: ids).pluck(:id, GogglesDb::Season::CHAMPIONSHIP_YEAR_SQL)
      end

      def folder_ids(data_dir)
        folder = data_dir.join('results.new')
        return [] unless folder.directory?

        folder.children.select { |child| child.directory? && child.basename.to_s.match?(SEASON_FOLDER) }.map { |child| child.basename.to_s.to_i }
      end

      # The waiting sources of the season (Candidates), read once per render.
      def waiting(season_id, context)
        context.memo([:pair_catch_up, season_id]) do
          scan = SeasonBoard::CatchUp::SeasonScan.new(season_id:, data_dir: context.data_dir)
          scan.candidates.reject { |candidate| candidate.facts&.already_imported? } + scan.switches
        end
      end

      def pair_item(year, candidates)
        item(
          key: "pair_catch_up:#{year}", kind: :pair_catch_up, band: :review, count: candidates.size,
          title: t(:title, pair: SeasonBoard::YearPairs.label(year)), detail: detail(candidates),
          subject: { year: }, since: candidates.filter_map { |candidate| candidate.source.mtime }.min,
          action: action(t(:action), url_helpers.season_board_path(year:))
        )
      end

      def detail(candidates)
        facts = candidates.filter_map(&:facts)
        ready = facts.count(&:ready_to_commit?)
        review = facts.count(&:plain_review?)
        [t(:waiting, count: candidates.size), (t(:ready, count: ready) if ready.positive?), (t(:review, count: review) if review.positive?)]
          .compact.join(' · ')
      end
    end
  end
end
