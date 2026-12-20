# frozen_string_literal: true

#
# = ExternalWatchJob
#
# One check of the FICR and Go&Swim event lists for the Season board season (0.20.32, ExternalWatch::Run,
# docs/plans/external-watchers-design.md): the listings are matched with the board rows and stored in the ops table
# 'external_listings'; the outcome is logged as an 'external_watch.checked' event (a warning when a site failed).
#
# Origin:
# - 'operator': the board's "Check FICR / Go&Swim" button; runs whatever the switches, and reuses a site
#   answer younger than ExternalWatch::Run::REUSE_WITHIN (10 minutes) instead of asking the site again;
# - 'auto' (default, so an enqueue without an origin is refused with the switch off): the daily recurring run
#   (config/recurring.yml); refused while the opt-in switch 'auto_external_watch'
#   (or the master switch) is off: with the switches at their defaults the app sends no request to the sites by itself.
#
# Light work (two or three JSON GETs): 'default' queue, never two checks at once. Returns the Run::Summary,
# :refused, or nil without a board season. Never raises out of the Run (it never raises).
#
class ExternalWatchJob < ApplicationJob
  queue_as :default

  limits_concurrency key: 'external_watch', to: 1, duration: 10.minutes

  def perform(origin: 'auto')
    @origin = origin.to_s == 'operator' ? 'operator' : 'auto'
    return :refused if @origin == 'auto' && !DataFix::Automation.enabled?(:auto_external_watch)

    season = SeasonBoard::Builder.latest_season
    return nil unless season

    summary = ExternalWatch::Run.call(season:, reuse_within: @origin == 'operator' ? ExternalWatch::Run::REUSE_WITHIN : nil)
    record_event(season, summary)
    # (0.20.34: the automatic crawl of the sure matches, only with the opt-in switch auto_external_crawl on)
    ExternalWatch::CrawlPlanner.call(season:) unless summary.error
    SeasonBoard::Notifier.ping # (0.20.33: the open boards reload their rows, so the new flags show)
    summary
  end

  private

  def record_event(season, summary)
    Ops.record_event!(kind: 'external_watch.checked', level: summary.ok? ? 'info' : 'warning', actor: @origin == 'auto' ? 'system' : 'operator',
                      season_id: season.id, subject_type: 'season', subject_key: season.id,
                      data: summary.sites.to_h { |site| [site.site, site.to_h.except(:site).transform_keys(&:to_s)] }
                                   .merge(summary.error ? { 'error' => summary.error } : {}),
                      link_path: Rails.application.routes.url_helpers.season_board_path)
  end
end
