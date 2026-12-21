# frozen_string_literal: true

module ExternalWatch
  #
  # = ExternalWatch::CrawlPlanner
  #
  # The automatic crawl of the FICR / Go&Swim matches (0.20.34, backlog W5), behind the opt-in switch
  # 'auto_external_crawl' (and the master one): called by ExternalWatchJob after each check. Queues, through
  # SeasonBoard::Scheduler.provider_crawl! (origin :auto, logged under the row's FIN event id), the crawl of the listings
  # - matched for sure and undecided, or confirmed by the operator (never probable, ambiguous or dismissed);
  # - of a meeting already ended (last date before today: the whole meeting is online);
  # - whose board row has no results anywhere (ExternalWatch::BoardListings.open?) and no crawl queued or running;
  # - never crawled automatically before (the trace: one 'external_watch.auto_crawl_queued' event per listing; a crawl
  #   that brought nothing is not retried by itself, the row's "Crawl from ..." button stays). (0.20.40) A crawl that never
  #   ran gives its attempt back: SourceCrawlJob writes 'external_watch.auto_crawl_released' when it refuses an automatic
  #   provider crawl at start (switch turned off meanwhile) or a DB restore drops it, or (0.20.46) when the crawl failed
  #   before reaching its provider (the local crawler not started, unreachable, or busy past 5 minutes); a listing is
  #   attempted while its last queued event is newer than its last released one. A trace that cannot be read queues
  #   nothing (fail closed);
  # one per row (FICR before Go&Swim), at most SeasonBoard::CrawlBudget.remaining (the automatic crawls outstanding
  # stay below its ceiling). The crawl arrives linked to its row; the source rule still puts the result PDF first.
  # Returns the FIN event ids queued. Never raises.
  #
  class CrawlPlanner
    EVENT_KIND = 'external_watch.auto_crawl_queued'
    RELEASED_KIND = 'external_watch.auto_crawl_released'

    def self.call(**options) = new(**options).call

    # - season: GogglesDb::Season (or any object with an id); rows: the board rows (nil: the stored board summary);
    # - activity_log: SeasonBoard::ActivityLog; now: Time.
    def initialize(season:, rows: nil, activity_log: SeasonBoard::ActivityLog.new, now: Time.current)
      @season = season
      @rows = rows
      @activity_log = activity_log
      @now = now
    end

    def call
      return [] unless DataFix::Automation.enabled?(:auto_external_crawl)

      @queued = []
      plan(SeasonBoard::CrawlBudget.remaining(@activity_log, now: @now)) if attempted
      @queued
    rescue StandardError => e
      Rails.logger.error("[ExternalWatch::CrawlPlanner] #{e.class}: #{e.message}")
      @queued || []
    end

    private

    def plan(budget)
      candidates.each do |listing|
        break if @queued.size >= budget || @trace_lost
        next if @queued.include?(listing.fin_event_id) || !crawlable?(listing)

        @queued << listing.fin_event_id if queued!(listing)
      end
    end

    def candidates
      Ops.safely([]) do
        Ops::ExternalListing.for_season(@season.id).matched.where(status: %w[new confirmed]).where(last_date: ...@now.to_date)
                            .order(:site, last_date: :desc).order(:id).to_a
      end
    end

    def rows_by_id
      @rows_by_id ||= (@rows || SeasonBoard::Snapshot.fetch(@season)&.rows || []).index_by { |row| row.fin_event_id.to_s }
    end

    # The listing ids (Strings) attempted: their last queued event newer than their last released one; nil when the
    # trace cannot be read.
    def attempted
      return @attempted if defined?(@attempted)

      @attempted = Ops.safely do
        queued = last_event_ids(EVENT_KIND)
        released = last_event_ids(RELEASED_KIND)
        queued.select { |key, id| id > released[key].to_i }.keys.to_set
      end
    end

    def last_event_ids(kind) = Ops::Event.where(kind:, subject_type: 'external_listing').group(:subject_key).maximum(:id)

    def crawlable?(listing)
      row = rows_by_id[listing.fin_event_id]
      row && BoardListings.open?(row) && !(row.respond_to?(:busy) && row.busy) && attempted.exclude?(listing.id.to_s) &&
        !@activity_log.busy?(listing.fin_event_id, kind: :crawl, now: @now)
    end

    # Leaves the trace, then queues the crawl of +listing+; true when queued. (Final review of 0.20.40) The trace comes
    # first: one that cannot be written queues nothing and ends the pass (else the same crawl came back at every
    # check); a crawl the scheduler refuses gives its attempt back at once.
    def queued!(listing) # rubocop:disable Naming/PredicateMethod
      unless trace!(EVENT_KIND, listing)
        @trace_lost = true
        return false
      end

      request = Sources::CrawlRequest.from(kind: listing.site, season_id: @season.id, url: listing.url, fin_event_id: listing.fin_event_id)
      return true if SeasonBoard::Scheduler.provider_crawl!(request:, origin: :auto)

      trace!(RELEASED_KIND, listing)
      false
    end

    def trace!(kind, listing)
      Ops.record_event!(kind:, actor: 'system', season_id: @season.id, subject_type: 'external_listing', subject_key: listing.id,
                        data: { 'site' => listing.site, 'title' => listing.title, 'url' => listing.url, 'fin_event_id' => listing.fin_event_id },
                        link_path: Rails.application.routes.url_helpers.season_board_path)
    end
  end
end
