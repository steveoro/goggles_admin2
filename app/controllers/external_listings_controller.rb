# frozen_string_literal: true

#
# = ExternalListingsController
#
# The operator's answers to the external watchers (0.20.33, docs/plans/external-watchers-design.md), from the Season
# board rows and the "Needs you" items (Inbox::Sources::ExternalMatches):
# - confirm: a probable or ambiguous listing belongs to one of its candidate rows (+fin_event_id+); never re-matched;
# - dismiss: not a FIN meeting, or not this one; never shown nor re-matched again;
# - crawl: queues the crawl of a matched listing (sure and undecided, confirmed or crawled) on its site's crawl kind,
#   linked to the row (SeasonBoard::Scheduler.provider_crawl!), for a row still without results whose meeting has
#   started. The crawl only writes files: the source rule (DataFix::SourceChoice) decides what is prepared.
# Each answer is an ops event ('external_watch.confirmed', 'external_watch.dismissed'). Needs the ops DB.
#
class ExternalListingsController < ApplicationController
  before_action :find_listing

  # [POST] season_board/external_listings/:id/confirm (fin_event_id)
  def confirm
    fin_event_id = params[:fin_event_id].to_s
    return answer(:warning, 'season_board.external_watch.flash.not_confirmed', root_path) unless @listing.undecided? && @listing.candidate_ids.include?(fin_event_id)

    decide!('confirmed', fin_event_id:)
    answer(:notice, 'season_board.external_watch.flash.confirmed', root_path, name: @listing.title)
  end

  # [POST] season_board/external_listings/:id/dismiss
  # With a fin_event_id ("Not this one" on one candidate row's question): only that row leaves the candidates; the
  # listing is dismissed once none is left (final review of 0.20.34).
  def dismiss
    row_id = params[:fin_event_id].to_s
    remaining = @listing.candidate_ids - [row_id]
    if row_id.present? && @listing.candidate_ids.include?(row_id) && remaining.any?
      @listing.update!(candidates: remaining, fin_event_id: (@listing.fin_event_id.to_s == row_id ? nil : @listing.fin_event_id))
    else
      decide!('dismissed')
    end
    answer(:notice, 'season_board.external_watch.flash.dismissed', root_path, name: @listing.title)
  end

  # [POST] season_board/external_listings/:id/crawl
  def crawl
    row = board_row
    refusal = crawl_refusal(row)
    return answer(:warning, "season_board.external_watch.flash.#{refusal}", SeasonBoard::ActionPaths.current_pair_path) if refusal

    request = Sources::CrawlRequest.from(kind: @listing.site, season_id: @listing.season_id, url: @listing.url, fin_event_id: @listing.fin_event_id)
    problems = request_problems(request)
    board = SeasonBoard::ActionPaths.current_pair_path
    return answer(:warning, 'season_board.external_watch.flash.crawl_invalid', board, name: @listing.title, problems:) if problems

    queued = SeasonBoard::Scheduler.provider_crawl!(request:, origin: :manual)
    flash[queued ? :notice : :warning] = I18n.t("season_board.external_watch.flash.#{queued ? 'crawl_queued' : 'crawl_busy'}", name: @listing.title)
    redirect_to(SeasonBoard::ActionPaths.current_pair_path(anchor: SeasonBoard::ActionPaths.row_dom_id(@listing.fin_event_id)))
  end

  private

  def find_listing
    @listing = Ops.safely { Ops::ExternalListing.find_by(id: params[:id]) if Ops.available? }
    head(:not_found) unless @listing
  end

  def decide!(status, fin_event_id: @listing.fin_event_id)
    @listing.update!(status:, fin_event_id:, decided_by: current_user&.id, decided_at: Time.current)
    Ops.record_event!(kind: "external_watch.#{status}", actor: 'operator', season_id: @listing.season_id, subject_type: 'external_listing',
                      subject_key: @listing.id, data: { 'site' => @listing.site, 'title' => @listing.title, 'fin_event_id' => fin_event_id,
                                                        'user_id' => current_user&.id },
                      link_path: SeasonBoard::ActionPaths.current_pair_path)
  end

  def board_row
    season = SeasonBoard::Builder.latest_season
    season && SeasonBoard::Snapshot.fetch(season)&.rows&.find { |row| row.fin_event_id.to_s == @listing.fin_event_id.to_s }
  end

  # (0.20.40) The problems of an invalid crawl request, as one localized text (nil when valid): never "already queued" for
  # a request the scheduler refuses as invalid.
  def request_problems(request)
    request.errors.map { |key| I18n.t("sources.crawl.errors.#{key}") }.join(', ').presence
  end

  def crawl_refusal(row)
    return :not_matched unless Ops::ExternalListing.matched.exists?(id: @listing.id)
    return :no_row unless row
    return :has_results unless ExternalWatch::BoardListings.open?(row)

    :not_started if @listing.first_date > Date.current
  end

  def answer(level, key, fallback, **options)
    flash[level] = I18n.t(key, **options)
    redirect_back_or_to(fallback)
  end
end
