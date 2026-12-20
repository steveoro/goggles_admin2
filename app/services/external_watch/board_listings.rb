# frozen_string_literal: true

module ExternalWatch
  #
  # = ExternalWatch::BoardListings
  #
  # What the Season board shows of the external listings (0.20.33), read from the ops table at each render (the stored
  # board summary does not hold them): the listings matched with each row (Ops::ExternalListing.matched: sure and
  # undecided, confirmed or crawled; never dismissed), the row flags 'results on FICR' / 'results on Go&Swim' and the
  # crawl buttons. Both only for a row still without results anywhere (OPEN_STATES: no results in the DB, no results
  # source on disk, nothing in review); the crawl only once the meeting has started.
  #
  module BoardListings
    OPEN_STATES = %i[structure_ready manifest_pending structure_committed crawled_no_manifest link_not_crawled not_linked].freeze

    module_function

    # { FIN event id => [Ops::ExternalListing] } of the season ({} without the ops DB).
    def for_board(season_id)
      Ops.safely({}) do
        next {} unless season_id && Ops.available?

        Ops::ExternalListing.for_season(season_id).matched.order(:site, :first_date, :id).group_by(&:fin_event_id)
      end
    end

    def open?(row) = OPEN_STATES.include?(row.state&.to_sym)

    # The flags of the row (:external_ficr, :external_goandswim).
    def flags_for(row, listings)
      open?(row) ? Array(listings).map { |listing| :"external_#{listing.site}" }.uniq : []
    end

    # The listings of the row that may be crawled now.
    def crawlable(row, listings, today: Date.current)
      open?(row) ? Array(listings).select { |listing| listing.first_date <= today } : []
    end
  end
end
