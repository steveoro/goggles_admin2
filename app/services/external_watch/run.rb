# frozen_string_literal: true

module ExternalWatch
  #
  # = ExternalWatch::Run
  #
  # One check of the external sites for a season (0.20.32): reads each site's list (Sites::Ficr, Sites::GoAndSwim),
  # matches every listing with the FIN rows of the season (Matcher; default rows: the Season board summary) and
  # stores it in the ops table 'external_listings' (Ops::ExternalListing):
  # - a listing seen for the first time is stored with its verdict; an undecided one ('new') is matched again at
  #   every run (a FIN row that appears later is found then; a sure match whose row is gone turns unmatched);
  # - a confirmed, dismissed or crawled listing only gets its site data and last_seen_at refreshed;
  # - a site that fails (error page, timeout, unexpected answer, a save error: 0.20.40) leaves its stored listings as they
  #   are; the other sites are summed up as usual;
  # - (0.20.40) with no FIN row to match (an empty or missing board summary), the stored undecided listings keep their
  #   verdict (no evidence against it); a new listing is stored unmatched and matched again at the next run.
  # The last answer of each site is kept in the ops snapshot 'external_watch:<site>:<season id>' (listings and error);
  # with reuse_within (Check now: 10 minutes) a younger answer without error and with listings (0.20.40) is used
  # instead of a new request.
  # Without the ops DB it does nothing (Summary#error). Never raises.
  #
  class Run
    SITES = { 'ficr' => Sites::Ficr, 'goandswim' => Sites::GoAndSwim }.freeze
    SNAPSHOT_PREFIX = 'external_watch:'
    REUSE_WITHIN = 10.minutes

    SiteSummary = Data.define(:site, :listings, :sure, :probable, :ambiguous, :error, :reused, :cap_hint)
    Summary = Data.define(:season_id, :sites, :error) do
      def ok? = error.nil? && sites.all? { |site| site.error.nil? }
    end

    def self.call(**options) = new(**options).call

    # - season: GogglesDb::Season (id, begin_date, end_date); rows: FIN rows for the Matcher (nil: the board summary);
    # - sites: site keys to read; now: the run's time; reuse_within: max age of a stored answer to reuse (nil: never).
    def initialize(season:, rows: nil, sites: SITES.keys, now: Time.current, reuse_within: nil, http: Http) # rubocop:disable Metrics/ParameterLists
      @season = season
      @rows = rows
      @sites = sites.map(&:to_s) & SITES.keys
      @now = now
      @reuse_within = reuse_within
      @http = http
    end

    def call
      return Summary.new(season_id: @season.id, sites: [], error: 'ops DB not available') unless Ops.available?

      matcher = Matcher.new(@rows || board_rows)
      Summary.new(season_id: @season.id, sites: @sites.map { |site| run_site(site, matcher) }, error: nil)
    rescue StandardError => e
      Rails.logger.error("[ExternalWatch::Run] #{e.class}: #{e.message}")
      Summary.new(season_id: @season&.id, sites: [], error: "#{e.class}: #{e.message}".truncate(200))
    end

    def self.snapshot_key(site, season_id) = "#{SNAPSHOT_PREFIX}#{site}:#{season_id}"

    private

    def board_rows
      SeasonBoard::Snapshot.fetch(@season)&.rows || []
    end

    def run_site(site, matcher)
      reused = false
      result, reused = answer_of(site)
      return site_summary(site, [], error: result.error, reused:) unless result.ok?

      records = Ops::ExternalListing.transaction do
        result.listings.map { |listing| store!(listing, matcher) }.tap { |stored| demote_twins!(stored) }
      end
      site_summary(site, records, error: nil, reused:)
    rescue StandardError => e
      Rails.logger.error("[ExternalWatch::Run] #{site}: #{e.class}: #{e.message}")
      site_summary(site, [], error: "#{e.class}: #{e.message}".truncate(200), reused:)
    end

    def site_summary(site, records, error:, reused:)
      verdicts = records.map(&:verdict).tally
      SiteSummary.new(site:, listings: records.size, sure: verdicts['sure'].to_i, probable: verdicts['probable'].to_i,
                      ambiguous: verdicts['ambiguous'].to_i, error:, reused:,
                      cap_hint: site == Sites::GoAndSwim::SITE && records.size == Sites::GoAndSwim::CAP_HINT)
    end

    # [SiteResult, reused?]
    def answer_of(site)
      key = self.class.snapshot_key(site, @season.id)
      stored = reusable(key)
      return [SiteResult.new(listings: stored, error: nil), true] if stored

      result = SITES.fetch(site).new(http: @http).listings(@season)
      Ops::Snapshot.find_or_initialize_by(key:)
                   .update!(payload: { 'listings' => result.listings.map { |listing| payload_of(listing) }, 'error' => result.error },
                            source: self.class.name, taken_at: @now)
      [result, false]
    end

    def reusable(key)
      return unless @reuse_within

      record = Ops::Snapshot.read(key)
      return unless record && record.taken_at > @now - @reuse_within && record.payload['error'].nil?

      Array(record.payload['listings']).map { |hash| listing_from(hash) }.presence
    end

    def payload_of(listing)
      listing.to_h.transform_keys(&:to_s).merge('first_date' => listing.first_date.iso8601, 'last_date' => listing.last_date.iso8601)
    end

    def listing_from(hash)
      Listing.new(**hash.symbolize_keys.slice(*Listing.members), first_date: Date.iso8601(hash['first_date']), last_date: Date.iso8601(hash['last_date']))
    end

    # (0.20.32 review) Two listings of one site on one row (the 1st and 2nd day of a championship, one meeting in two
    # pools) are never sure: an undecided sure listing turns probable when another listing of the site is sure on its
    # row, or confirmed or crawled for it. The operator picks the right one from "Needs you".
    def demote_twins!(records)
      taken = records.select(&:holds_row?).map(&:fin_event_id).tally
      records.each { |rec| rec.update!(verdict: 'probable') if rec.undecided_sure? && taken[rec.fin_event_id] > 1 }
    end

    def store!(listing, matcher)
      record = Ops::ExternalListing.find_or_initialize_by(site: listing.site, external_id: listing.external_id)
      record.assign_attributes(title: listing.title, first_date: listing.first_date, last_date: listing.last_date, town: listing.town,
                               url: listing.url, season_id: @season.id, last_seen_at: @now)
      record.first_seen_at ||= @now
      if record.new_record? || (record.undecided? && matcher.rows?)
        match = matcher.call(listing)
        record.assign_attributes(verdict: match.verdict.to_s, fin_event_id: match.fin_event_id, candidates: match.candidates)
      end
      record.save!
      record
    end
  end
end
