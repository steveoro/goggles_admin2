# frozen_string_literal: true

module Inbox
  module Sources
    #
    # = Inbox::Sources::ExternalMatches
    #
    # The FICR / Go&Swim listings the external watchers matched with a board row only by a doubt (0.20.33,
    # ExternalWatch::Matcher: probable or ambiguous), until the operator decides: one item per listing and candidate row
    # still on the board without results (ExternalWatch::BoardListings.open?: the item resolves by itself once the
    # row has results in the DB, on disk or in review) ("is <listing> the meeting <row>?"), newest MAX_ITEMS. "Confirm" (POST
    # season_board/external_listings/:id/confirm with the row) and "Not this one" (POST .../dismiss, the secondary link)
    # are answered by ExternalListingsController. The sure matches need no answer: they show on their board row.
    #
    # Key: 'external_match:<listing id>:<FIN event id>'. Needs the ops DB (the listings live there).
    #
    class ExternalMatches < Inbox::Source
      MAX_ITEMS = 10

      def self.enabled?(context)
        context.ops_available?
      end

      def items(context)
        summary = context.board_snapshot
        return [] unless summary

        names = summary.rows.select { |row| ExternalWatch::BoardListings.open?(row) }.to_h { |row| [row.fin_event_id.to_s, row.name] }
        # (0.20.40) every doubtful listing of the season (a few dozen at most), filtered on the open rows before the limit:
        # the newest ones, all on rows that have results by now, never hide an older question
        listings = Ops.safely([]) { Ops::ExternalListing.for_season(summary.season_id).doubtful.order(first_seen_at: :desc).to_a }
        listings.lazy.flat_map { |listing| items_for(listing, names) }.first(MAX_ITEMS)
      end

      private

      def items_for(listing, names)
        candidates = listing.candidate_ids
        candidates.select { |fin_event_id| names.key?(fin_event_id) }.map do |fin_event_id|
          item(
            key: "external_match:#{listing.id}:#{fin_event_id}", kind: :external_match, band: :acquire,
            title: t(:title, site: I18n.t("season_board.external_watch.sites.#{listing.site}"), title: listing.title, name: names[fin_event_id]),
            detail: detail_of(listing, candidates.size), subject: { fin_event_id:, external_listing_id: listing.id },
            action: action(t(:confirm), url_helpers.season_board_external_confirm_path(listing), http_method: :post, params: { fin_event_id: }),
            secondary_action: action(t(:dismiss), url_helpers.season_board_external_dismiss_path(listing), http_method: :post, params: { fin_event_id: }),
            since: listing.first_seen_at
          )
        end
      end

      def detail_of(listing, count)
        dates = [listing.first_date, listing.last_date].compact.uniq.map { |date| date.strftime('%d/%m/%Y') }.join(' - ')
        town = listing.town.present? ? ", #{listing.town}" : ''
        return t(:detail_ambiguous, dates:, town:, count:) if listing.verdict == 'ambiguous'
        return t(:detail_twin, dates:, town:, site: I18n.t("season_board.external_watch.sites.#{listing.site}")) if twin?(listing)

        t(:detail_probable, dates:, town:)
      end

      # Another listing of the same site on the same row, not dismissed (ExternalWatch::Run turned both probable).
      def twin?(listing)
        Ops.safely(false) do
          Ops::ExternalListing.for_season(listing.season_id).where(site: listing.site, fin_event_id: listing.fin_event_id)
                              .where.not(id: listing.id).where.not(status: 'dismissed').exists?
        end
      end
    end
  end
end
