# frozen_string_literal: true

#
# = ExternalWatch
#
# The FICR and Go&Swim results watchers (0.20.32, docs/plans/external-watchers-design.md): each site's event list
# is read (one request per FICR year, one Go&Swim request), turned into Listings, matched with the FIN rows of the
# Season board (ExternalWatch::Matcher) and stored in the ops table 'external_listings' (ExternalWatch::Run).
#
module ExternalWatch
  # One event of a site's list.
  # - site: 'ficr' or 'goandswim' (the crawl kind of its url);
  # - external_id: the site's id ('<year>/<team code>/<meeting>' for FICR, the eventId for Go&Swim);
  # - title, first_date, last_date, town (nil for Go&Swim: its list has none);
  # - url: the meeting URL the crawl kind accepts; season_key: the FICR year or the Go&Swim season ('26-27').
  Listing = Data.define(:site, :external_id, :title, :first_date, :last_date, :town, :url, :season_key)

  # What a site adapter answers: the listings of the season, or an error (then no listing at all).
  SiteResult = Data.define(:listings, :error) do
    def self.failed(error) = new(listings: [], error:)
    def ok? = error.nil?
  end
end
