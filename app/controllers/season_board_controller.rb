# frozen_string_literal: true

# = SeasonBoardController
#
# One-page weekly flow for the latest MASFIN season: one row per FIN calendar row, with the linked
# local meeting, the pipeline state and a single next action (see SeasonBoard::Builder).
#
# The actions that start work (+crawl+, +extract+, +link+) take only the FIN event ID: the URLs are
# always looked up from the current board rows (the stored board summary, see SeasonBoard::Snapshot,
# fresh by fingerprint), never from the request params. These POST actions run no board build of
# their own while the stored summary is fresh.
#
# +link+ writes the local DB and an Outbox script: it passes the DB sync gate first (Drift::Gate, scope
# :board_write: red and amber warn, nothing blocks). A warning not ticked yet renders a confirmation page whose
# form posts the same link again with <tt>drift_ack=1</tt>.
#
# Pipeline automation (phase 10): +prepare+ queues a DataFixPrepareJob for the row's source (the "Prepare" and
# "Retry" buttons; phases 1-5 only, never a commit), +hold+ toggles the row hold (no automatic prepare; the row's
# "Auto-prepare" switch, answered with a turbo stream of the rows frame). The header's "Prepare all" button posts to
# SeasonBoard::CatchUpsController (0.20.53: the planner pass and the catch-up of the pair shown). Nothing here commits
# or pushes.
#
# Filters (SeasonBoard::Filters): an explicit choice (a chip or toggle link, marker <tt>filters=1</tt>, or a deep link
# with filter params) is stored in the cookie +season_board_filters+; a request without one (the sidebar link, the
# redirects after every POST, the live refresh, the turbo stream of +hold+) restores the last choice from it.
#
# Year pairs (0.20.48, SeasonBoard::PairChoice / PairView): the page shows the seasons of one championship year. The
# current pair is the board of the latest FIN season (above) with the rows of the other seasons of its year (LEN, FINA,
# ...) slotted in by date; a past pair lists the rows of its seasons (SeasonBoard::SeasonRows), read live, with no board
# action and nothing automatic. The 'year' param picks the pair (remembered in the ops setting 'season_board.year', never
# by the live refresh, which carries the year of the page); a link about the FIN board (pair=current: the FIN calendar
# alert, the dashboard, the inbox; or a link to a board row or state) opens the current pair, and so does the page
# after a board action (every POST here remembers the current pair).
#
class SeasonBoardController < ApplicationController # rubocop:disable Metrics/ClassLength
  # Extraction engines offered by the existing manifest extraction form (see pull/calendar_meetings):
  ENGINES = %w[devin ollama].freeze

  before_action :set_season, except: :index
  before_action :remember_current_pair, except: :index
  helper_method :rows_frame_locals

  # [GET] The board, always built live (the build is stored as the board summary).
  # Filters (all optional; see SeasonBoard::Filters for their cookie):
  # - state: shows only the rows in that state;
  # - show_unlinked: includes the rows w/o a FIN link (state not_linked);
  # - show_done: includes the past rows already committed with results;
  # - status: shows only the rows of the pair with that status (SeasonBoard::PairStatus);
  # - filters=1: marks an explicit choice (stored even when it filters nothing, e.g. the "All" chip).
  # - year: the year pair to show (see the class notes).
  # With <tt>frame=1</tt> only the rows frame ('season-board-rows') is rendered, without the layout
  # (used by the live refresh, see season_board_controller.js; it never stores the filters).
  def index
    season = SeasonBoard::Builder.latest_season
    if season.nil?
      flash[:warning] = I18n.t('season_board.flash.no_season')
      redirect_to(root_path) && return
    end

    @season = season
    build_pair(chosen_year)
    assign_filters(store: params[:frame].blank?)
    @entries = visible_entries
    render_rows_frame if params[:frame].present?
  end

  # [POST] Queues a crawl of the FIN results page of the row (used by :crawl & :check_results).
  def crawl
    row = find_row
    redirect_to(season_board_path) && return unless row

    enqueue(row, :crawl_queued) do
      SeasonBoard::Scheduler.crawl!(season_id: @season.id, fin_event_id: row.fin_event_id, url: row.url, origin: :manual)
    end
    redirect_to(season_board_path)
  end

  # [POST] Queues the manifest extraction for the row. Optional <tt>engine</tt> (devin|ollama).
  def extract
    row = find_row
    redirect_to(season_board_path) && return unless row

    engine = params[:engine].presence
    if engine && ENGINES.exclude?(engine)
      flash[:error] = I18n.t('season_board.flash.invalid_engine', engine:)
    else
      # (the pending PDF too: a Sources extraction of the same file also makes the row busy, phase 15)
      pdf_path = row.next_action&.params&.dig(:pdf_path)
      enqueue(row, :extract_queued) { SeasonBoard::Scheduler.extract!(season_id: @season.id, fin_event_id: row.fin_event_id, engine:, pdf_path:) }
    end
    redirect_to(season_board_path)
  end

  # [POST] Queues a Data-Fix prepare (DataFixPrepareJob, origin operator) of the row's source: "Prepare" / "Retry".
  def prepare
    row = find_row
    redirect_to(season_board_path) && return unless row

    source_path = row_source_path(row)
    if source_path.blank?
      flash[:warning] = I18n.t('pipeline_automation.flash.no_source', fin_event_id: row.fin_event_id)
    else
      enqueue(row, :prepare_queued, busy_key: :prepare_busy) do
        SeasonBoard::Scheduler.prepare!(season_id: @season.id, source_path:, origin: :operator, fin_event_id: row.fin_event_id).present?
      end
    end
    redirect_to(season_board_path(anchor: SeasonBoard::ActionPaths.row_dom_id(row.fin_event_id)))
  end

  # [POST] Holds (hold=1) or releases (hold=0) the row's source: a held source is never prepared automatically.
  # A Turbo request (the row's "Auto-prepare" switch) is answered with a turbo stream replacing the content of the
  # rows frame (rebuilt, with the stored filters) and the toasts; any other request is redirected to the board row
  # (the filters are restored from their cookie).
  def hold
    row = find_row
    flash_hold_result(row, params[:hold].to_s == '1') if row
    # (html first: the answer to an Accept '*/*' request)
    respond_to do |format|
      format.html do
        redirect_to(row ? season_board_path(anchor: SeasonBoard::ActionPaths.row_dom_id(row.fin_event_id)) : season_board_path)
      end
      # (no season: nothing was stored, the redirect never leaves the switch in an unstored position)
      format.turbo_stream { @season ? render_rows_stream : redirect_to(season_board_path) }
    end
  end

  # [POST] "Switch to the results" (0.20.9): hands the row's structure-only review over to the results now on disk
  # (SeasonBoard::ResultsHandover, forced: edited steps go to the backup folder too; on a live build of the row, the
  # stored summary has no file facts), then asks for a planner pass, which prepares the results source.
  def handover
    row = find_row
    redirect_to(season_board_path) && return unless row

    board_row = SeasonBoard::Snapshot.build!(@season).rows.find { |built| built.fin_event_id == row.fin_event_id }
    outcome = SeasonBoard::ResultsHandover.new(season_id: @season.id).call(board_row, origin: :manual, user_id: current_user&.id, force: true)
    flash_handover(row.fin_event_id, outcome)
    PipelinePlannerJob.enqueue_after(:results_handover) if outcome.done?
    redirect_to(season_board_path(anchor: SeasonBoard::ActionPaths.row_dom_id(row.fin_event_id)))
  end

  # [POST] "Check FICR / Go&Swim" (0.20.32): queues the operator check of the two sites' event lists (ExternalWatchJob;
  # an answer younger than 10 minutes is reused).
  def external_check
    ExternalWatchJob.perform_later(origin: 'operator')
    flash[:info] = I18n.t('season_board.external_watch.started')
    redirect_to(season_board_path)
  end

  # [POST] Links the FIN event of the row to an existing (orphan) calendar row.
  def link
    row = find_row
    redirect_to(season_board_path) && return unless row

    calendar_id = params[:calendar_id].to_i
    if calendar_id.zero?
      flash[:warning] = I18n.t('season_board.flash.link_missing_params')
      redirect_to(season_board_path) && return
    end
    return if refused_by_drift_gate?(row, calendar_id)

    result = SeasonBoard::CalendarLinker.new(season: @season, calendar_id:, fin_event_id: row.fin_event_id,
                                             results_link: row.url).call
    flash_link_result(result, row, calendar_id)
    redirect_to(season_board_path)
  end

  private

  # DB sync gate of the board writes (scope :board_write). Returns true after rendering the confirmation page
  # (a warning not ticked yet) or redirecting (a blocking verdict: never for this scope, kept for safety).
  # 0.10.102: a row whose link is adopted from the FIN 'Eventi' calendar always gets the confirmation page first
  # (the operator ticks +adopted_ack+: the FIN id and link come from a calendar file, not from the summary page).
  def refused_by_drift_gate?(row, calendar_id)
    @gate = Drift::Gate.check(scope: :board_write, acknowledged: params[:drift_ack].to_s == '1')
    @adopted_unconfirmed = row.flag?(:link_adopted) && params[:adopted_ack].to_s != '1'
    return false if @gate.allowed? && !@adopted_unconfirmed

    if @gate.block?
      flash[:error] = I18n.t('db_sync.gate.blocked', summary: @gate.summary)
      redirect_to(db_sync_path)
    else
      @row = row
      @calendar_id = calendar_id
      render(:confirm_link, status: :unprocessable_content)
    end
    true
  end

  # Renders only the rows frame partial, without the layout (live refresh).
  def render_rows_frame
    render(partial: 'season_board/rows_frame', locals: rows_frame_locals, layout: false)
  end

  # Turbo stream of a row action: the content of the rows frame (a fresh build, the stored filters) and the toasts
  # (shown by this response only).
  def render_rows_stream
    build_pair(SeasonBoard::YearPairs.year_of(@season))
    assign_filters(store: false)
    @entries = visible_entries
    render(turbo_stream: helpers.safe_join([
                                             turbo_stream.update('season-board-rows', partial: 'season_board/rows_frame_content',
                                                                                      locals: rows_frame_locals),
                                             turbo_stream.update('flash-messages-container', partial: 'goggles/flash_messages')
                                           ]))
    flash.discard
  end

  # Locals of the 'season_board/rows_frame' partial.
  def rows_frame_locals
    {
      pair: @pair, entries: @entries, board: @board, state_counts: @state_counts, unlinked_count: @unlinked_count,
      done_count: @done_count, state_filter: @state_filter, status_filter: @status_filter, show_unlinked: @show_unlinked,
      show_done: @show_done
    }
  end

  # Loads the current season (never from params)
  def set_season
    @season = SeasonBoard::Builder.latest_season
  end

  # Returns the current board row (a SeasonBoard::Snapshot::Row, from the stored board summary when
  # fresh, else from a new build) for the FIN event ID param and having a FIN URL, or nil after
  # setting the refusal flash.
  def find_row
    fin_event_id = params[:fin_event_id].to_s.strip
    if @season.nil?
      flash[:warning] = I18n.t('season_board.flash.no_season')
      return
    end

    row = SeasonBoard::Snapshot.fetch(@season).rows.find do |r|
      r.fin_event_id.present? && r.fin_event_id == fin_event_id && r.url.present?
    end
    flash[:error] = I18n.t('season_board.flash.unknown_row', fin_event_id:) unless row
    row
  end

  # Runs the Scheduler call in the block, setting the flash for its outcome (block result true: queued,
  # false: busy). The Scheduler re-raises when the enqueue itself fails (e.g. missing queue database):
  # the error is shown in the flash instead of a 500.
  # (+queued_key+ / +busy_key+: under season_board.flash, or pipeline_automation.flash for the prepare)
  def enqueue(row, queued_key, busy_key: :busy)
    fin_event_id = row.fin_event_id
    scope = queued_key == :prepare_queued ? 'pipeline_automation.flash' : 'season_board.flash'
    if yield
      flash[:info] = I18n.t("#{scope}.#{queued_key}", fin_event_id:)
    else
      flash[:warning] = I18n.t("#{busy_key == :busy ? 'season_board.flash' : scope}.#{busy_key}", fin_event_id:)
    end
  rescue StandardError => e
    Rails.logger.error("[SeasonBoardController] enqueue failed for FIN #{fin_event_id}: #{e.class}: #{e.message}")
    flash[:error] = I18n.t('season_board.flash.enqueue_failed', fin_event_id:, error: e.message)
  end

  def flash_handover(fin_event_id, outcome)
    if outcome.done?
      flash[:info] = I18n.t('season_board.flash.handover_done', fin_event_id:, moves: outcome.moves, folder: outcome.backup_dir)
    else
      reason = I18n.t("season_board.flash.handover_reasons.#{outcome.reason}")
      flash[:warning] = I18n.t('season_board.flash.handover_skipped', fin_event_id:, reason:)
    end
  end

  # Source of the row (the file the review / commit actions of its next action point to), or nil.
  def row_source_path(row)
    row.next_action&.params&.dig(:file_path).presence
  end

  def flash_hold_result(row, held)
    source_path = row_source_path(row)
    fin_event_id = row.fin_event_id
    if source_path.blank? || !Ops.available?
      flash[:warning] = I18n.t('pipeline_automation.flash.no_source', fin_event_id:)
    elsif store_hold(source_path, held, row)
      flash[:info] = I18n.t("pipeline_automation.flash.#{held ? 'held' : 'released'}", fin_event_id:)
    else
      flash[:error] = I18n.t('pipeline_automation.flash.hold_failed', fin_event_id:)
    end
  end

  # Stores the row hold on the Ops::PipelineSource of the source (+ an 'automation.row_held' / '_released' event).
  def store_hold(source_path, held, row)
    Ops.safely(false) do
      season_id = Ops::PipelineSource.season_id_for(source_path)
      source = Ops::PipelineSource.for_path!(source_path, season_id: season_id.positive? ? season_id : @season.id)
      source.update!(auto_prepare: !held)
      Ops.record_event!(kind: "automation.row_#{held ? 'held' : 'released'}", level: 'info', actor: 'operator', season_id: @season.id,
                        subject_type: 'fin_event', subject_key: row.fin_event_id,
                        data: { 'base' => source.base, 'user_id' => current_user&.id }, link_path: season_board_path)
      SeasonBoard::Snapshot.invalidate!(@season.id)
      true
    end
  end

  def flash_link_result(result, row, calendar_id)
    if !result.success?
      flash[:error] = I18n.t('season_board.flash.link_failed', error: result.error)
    elsif result.sql_path.present?
      flash[:notice] = I18n.t('season_board.flash.linked', fin_event_id: row.fin_event_id, calendar_id:,
                                                           file: File.basename(result.sql_path))
    else
      flash[:info] = I18n.t('season_board.flash.linked_no_changes', fin_event_id: row.fin_event_id, calendar_id:)
    end
  end

  # Filters of the request: an explicit choice (stored in the cookie when +store+), else the cookie's (a row link whose
  # row they would hide shows the whole board, see #reveal_linked_row).
  def assign_filters(store: true)
    filters = if SeasonBoard::Filters.explicit?(params)
                SeasonBoard::Filters.from_params(params).tap { |chosen| store_filters(chosen) if store }
              else
                reveal_linked_row(SeasonBoard::Filters.load(cookies[SeasonBoard::Filters.cookie_name]))
              end
    @state_filter = filters.state
    @status_filter = filters.status
    @show_unlinked = filters.show_unlinked
    @show_done = filters.show_done
  end

  # Stores the filters in their cookie (deleted when nothing is filtered).
  def store_filters(filters)
    value = filters.to_cookie
    if value
      cookies[SeasonBoard::Filters.cookie_name] = { value:, expires: 1.year, httponly: true, same_site: :lax }
    else
      cookies.delete(SeasonBoard::Filters.cookie_name)
    end
  end

  # The year pair of the request: the 'year' param (or the remembered one, see SeasonBoard::PairChoice); a link to a board
  # row or state without a 'year' param opens the current pair (and remembers it).
  def chosen_year
    current = SeasonBoard::YearPairs.year_of(@season)
    store = params[:frame].blank?
    return SeasonBoard::PairChoice.call(current.to_s, store:) || current if current_pair_link?

    SeasonBoard::PairChoice.call(params[:year], store:) || current
  end

  # True for a link about the FIN board: pair=current (SeasonBoard::ActionPaths.current_pair_path), or a link to a board
  # row or state without a year (ActionPaths.board_row_path, the dashboard chips).
  def current_pair_link?
    params[:pair] == 'current' || (params[:year].blank? && (params[:row].present? || params[:state].present?))
  end

  # A board action (every POST here acts on the board's FIN season): the page after it shows the current pair.
  def remember_current_pair
    SeasonBoard::PairChoice.call(SeasonBoard::YearPairs.year_of(@season).to_s) if @season
  end

  # The pair of +year+ (@pair): the board of the latest FIN season (@board, built live and stored as the board summary)
  # when that season is one of the pair's, plus the rows of the pair's other seasons; (0.20.53, full page only) the
  # catch-up plan of those seasons (@catch_up_plan), on the same per-season indexes.
  def build_pair(year)
    @year = year
    @pair_years = SeasonBoard::YearPairs.years
    @pair_seasons = SeasonBoard::YearPairs.seasons(year)
    @board = @pair_seasons.include?(@season) ? SeasonBoard::Snapshot.build!(@season) : nil
    other_seasons = @pair_seasons - [@season]
    indexes = other_seasons.to_h { |season| [season.id, season_indexes(season)] }
    season_rows = other_seasons.flat_map do |season|
      season_index = indexes[season.id]
      SeasonBoard::SeasonRows.new(season:, disk_index: season_index[:disk], db_index: season_index[:db], pipeline_index: season_index[:pipeline]).call
    end
    @pair = SeasonBoard::PairView.new(year:, board: @board, season_rows:)
    @catch_up_plan = catch_up_plan(other_seasons, indexes) if params[:frame].blank?
    assign_counts
  end

  def season_indexes(season)
    { disk: SeasonBoard::DiskIndex.new(season_id: season.id), db: SeasonBoard::DbIndex.new(season_id: season.id),
      pipeline: SeasonBoard::PipelineIndex.new(season_id: season.id) }
  end

  # The catch-up plan of the pair's other seasons (nil without the ops DB, or when it cannot be read: the button then
  # shows nothing to do). The board season's rows in progress come from the board just built, else its stored summary
  # (none: no wait shown; a past pair never builds the board, the pass reads it fresh).
  def catch_up_plan(seasons, indexes)
    return nil unless Ops.available?

    board_counts = (@board || SeasonBoard::Snapshot.read(@season))&.state_counts || {}
    SeasonBoard::CatchUp.new(seasons:, board_season: @season, indexes:, board_counts:).plan
  rescue StandardError => e
    Rails.logger.error("[SeasonBoardController] catch-up plan of #{@year} unreadable: #{e.class}: #{e.message}")
    nil
  end

  def assign_counts
    @state_counts = @board ? @board.state_counts : {}
    @unlinked_count = @board ? @board.unlinked_count : 0
    @done_count = @pair.done_count
  end

  # The restored +filters+, or no filter at all (unlinked and done rows shown too) when they would hide the row named
  # by the +row+ param (a FIN event ID: the row links of SeasonBoard::ActionPaths.board_row_path). For this request
  # only: nothing is stored, and +row+ is no filter param.
  def reveal_linked_row(filters)
    fin_event_id = params[:row].to_s.strip
    row = @board.rows.find { |candidate| candidate.fin_event_id.to_s == fin_event_id } if @board && fin_event_id.present?
    return filters if row.nil? || @pair.visible(filters).any? { |entry| entry.row.equal?(row) }

    SeasonBoard::Filters.new(state: nil, show_unlinked: true, show_done: true)
  end

  # The entries of the pair the request's filters show.
  def visible_entries
    @pair.visible(SeasonBoard::Filters.new(state: @state_filter, status: @status_filter, show_unlinked: @show_unlinked,
                                           show_done: @show_done))
  end
end
