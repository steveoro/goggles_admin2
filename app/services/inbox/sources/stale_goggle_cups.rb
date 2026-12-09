# frozen_string_literal: true

module Inbox
  module Sources
    #
    # = Inbox::Sources::StaleGoggleCups
    #
    # (0.20.10) One item per GoggleCup whose stored ranking no longer matches the local results, as last stored by
    # GoggleCups::FreshnessJob (ops snapshot 'goggle_cups:freshness'; never computed here, never the API). The action
    # opens the cup page, where the banner offers "Recompute ranking"; while some of its new meetings are not on
    # production yet the item says to push them first.
    #
    # Key: 'goggle_cup:<id>:stale'.
    #
    class StaleGoggleCups < Inbox::Source
      def self.more_path
        Rails.application.routes.url_helpers.goggles_cup_preview_path
      end

      def self.enabled?(context)
        context.ops_available?
      end

      def items(context)
        snapshot = Ops.safely { Ops::Snapshot.read(GoggleCups::FreshnessJob::SNAPSHOT_KEY) }
        payload = snapshot&.payload
        return [] unless payload.is_a?(Hash)

        Array(payload['cups']).filter_map { |cup| item_for(cup, snapshot, context) }
      end

      private

      def item_for(cup, snapshot, context)
        return unless cup.is_a?(Hash) && cup['id']

        item(
          key: "goggle_cup:#{cup['id']}:stale", kind: :goggle_cup_stale, band: :review,
          title: t(:title, name: cup['description'], year: cup['season_year']), detail: detail_for(cup),
          subject: { goggle_cup_id: cup['id'] }, action: open_action(cup), since: snapshot.taken_at || context.now
        )
      end

      # How many swimmers change, with which meetings; "push first" while one is not on production.
      def detail_for(cup)
        meetings = Array(cup['meetings']).pluck('name').compact_blank.join(', ')
        key = if meetings.empty? then :detail_scores
              elsif Array(cup['unpushed_meeting_ids']).any? then :detail_push_first
              else :detail
              end
        t(key, count: cup['changed_swimmers'].to_i, meetings:)
      end

      # Opens the cup page (where the freshness banner offers the recompute).
      def open_action(cup)
        action(t(:action), url_helpers.goggles_cup_preview_path(goggle_cup_id: cup['id'], season_year: cup['season_year'], team_id: cup['team_id']))
      end
    end
  end
end
