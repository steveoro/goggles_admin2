# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::ExternalCrawlComponent
  #
  # The "Crawl from FICR" / "Crawl from Go&Swim" buttons of a board row (0.20.33): one per listing matched with the row
  # that may be crawled now (ExternalWatch::BoardListings.crawlable: a row still without results, a meeting already
  # started), each with a link to the listing on its site. POST season_board/external_listings/:id/crawl
  # (ExternalListingsController#crawl); disabled while the row is busy. Renders nothing otherwise.
  #
  class ExternalCrawlComponent < ViewComponent::Base
    # - row: the board row; listings: its matched Ops::ExternalListing rows; csrf_token: as in SeasonBoard::RowComponent
    def initialize(row:, listings:, csrf_token: nil)
      super()
      @row = row
      @listings = ExternalWatch::BoardListings.crawlable(row, listings)
      @csrf_token = csrf_token
    end

    def render? = @listings.any?

    def call
      tag.div(class: 'd-flex flex-wrap align-items-center gap-2 mt-1 season-board-external-actions') do
        safe_join(@listings.map { |listing| crawl_form(listing) })
      end
    end

    private

    def crawl_form(listing)
      site = t("season_board.external_watch.sites.#{listing.site}")
      form_with(url: season_board_external_crawl_path(listing), method: :post, authenticity_token: false, class: 'd-inline-flex align-items-center gap-1',
                data: { turbo_frame: '_top', external_listing: listing.id }) do
        token = (hidden_field_tag(:authenticity_token, @csrf_token, id: nil) if @csrf_token)
        safe_join([token, crawl_button(listing, site), listing_link(listing, site)].compact)
      end
    end

    def crawl_button(listing, site)
      title = t('season_board.external_watch.crawl_tooltip', title: listing.title, date: l(listing.first_date), site:)
      tag.button(t("season_board.external_watch.crawl.#{listing.site}"), type: 'submit', class: 'btn btn-sm btn-outline-primary', title:,
                                                                         disabled: @row.busy || nil)
    end

    def listing_link(listing, site)
      link_to(listing.url, target: '_blank', rel: 'noopener', class: 'small', title: t('season_board.external_watch.open_listing', site:)) do
        tag.i(class: 'fa-solid fa-arrow-up-right-from-square', 'aria-hidden': 'true')
      end
    end
  end
end
