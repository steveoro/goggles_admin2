# frozen_string_literal: true

#
# = PdfExtractJob
#
# Extracts one result PDF with the profile engine (PdfResults::Extraction: word geometry, layout profile, LT4 file
# '<base>-lt4.json' in 'results.new/<season>') in the background and stores the outcome in the ops DB
# (PdfResults::ScanState, engine 'profile', Ops::Snapshot 'pdf_scan:<sha1>', the key of the legacy scan: the two share
# the "already pending" refusal), pinging the open PDF page (AppNotificationsChannel, DOM id NOTIFY_DOM_ID, the one of
# PdfScanJob) and recording an ops event ('sources.pdf_extract_finished' / 'sources.pdf_extract_failed', with the
# 'origin' of the run).
#
# Runs on the 'pipeline' worker with priority 10 (a queued commit, priority 0, runs first). Enqueued by
# Sources::PdfsController (an operator click, origin 'operator') and, P11b, by SeasonBoard::Scheduler.pdf_extract!
# (origin 'auto', the automatic mode behind the 'automation.auto_pdf_extract' switch, at the Scheduler's AUTO_PRIORITY);
# never by a commit or push path. Never raises (no retries): a failure is stored on the state.
#
# An automatic run (P11b) also: refuses to start while 'automation.auto_pdf_extract' is off or unreadable (state
# refused, not an outcome); tracks the attempt in SeasonBoard::ActivityLog under the FIN id of its board row (kind
# :extract: running, then done for ok / exists, failed otherwise); and ends by dropping the board summary, pinging the
# board and enqueuing a PipelinePlannerJob pass (the new LT4 is then prepared like any results source).
#
# A forced run with +rebuild+ (an LT4 written by an older version of its layout profile: the Data-Fix button, or the
# planner for a source without operator edits) then rebuilds, after a successful extraction only, the Data-Fix steps
# the new extraction changed (DataFix::PdfRebuild, against the backup of the replaced LT4). A failing rebuild leaves
# the extraction done and records 'datafix.pdf_rebuild_failed' (the steps then show as stale); one refused because
# another owner holds the build lease is tried again later (DataFixPdfRebuildJob).
#
class PdfExtractJob < ApplicationJob
  queue_as :pipeline
  queue_with_priority 10

  # Ping of the PDF pages (the same as PdfScanJob: the page reloads its frames on it).
  NOTIFY_DOM_ID = PdfScanJob::NOTIFY_DOM_ID
  ORIGINS = %w[operator auto].freeze

  # Base 'crawler/data' folder (nil: Sources.data_root).
  class_attribute :data_dir, default: nil

  # - pdf_path: the PDF (a real path in 'pdfs/<season>'); force: replace the LT4 of a previous extraction (backed up);
  # - origin: 'operator' (default) or 'auto'; fin_event_id / season_id: the board row of an automatic run;
  # - rebuild: after a successful forced extraction, rebuild the Data-Fix steps it changed (DataFix::PdfRebuild);
  # - prepare_up_to: after a successful extraction, queue the prepare of the LT4 up to that step (0.20.53, the catch-up of
  #   a year pair, SeasonBoard::CatchUp: origin operator, stopping for a meeting with results, CATCH_UP_PRIORITY);
  # - profile: the layout profile chosen by the operator, read on every page (0.20.57; nil: the one stored on the state of
  #   the PDF, PdfResults::ScanState#forced_profile, else the one recognised from its pages).
  def perform(pdf_path:, force: false, origin: nil, fin_event_id: nil, season_id: nil, rebuild: false, prepare_up_to: nil, profile: nil) # rubocop:disable Metrics/ParameterLists
    setup(origin, fin_event_id, season_id, pdf_path)
    return refuse(pdf_path, 'automation_paused') if auto? && !DataFix::Automation.enabled?(:auto_pdf_extract)

    activity(:start)
    result = extract(pdf_path, force, profile)
    follow_up(pdf_path, result, rebuild, prepare_up_to) if result.ok?
    activity(:finish, status: %i[ok exists].include?(result.status) ? :done : :failed, message: "#{File.basename(pdf_path.to_s)}: #{result.message}")
  rescue StandardError => e
    fail_run(pdf_path, e)
  ensure
    ping
    after_automatic_run if auto?
  end

  private

  # An exception: stored as a failure (state, event, activity entry of an automatic run).
  def fail_run(pdf_path, error)
    Rails.logger.error("[PdfExtractJob] #{File.basename(pdf_path.to_s)}: #{error.class}: #{error.message}")
    PdfResults::ScanState.fail!(pdf_path, "#{error.class}: #{error.message}")
    record_failure(pdf_path, error.message)
    activity(:finish, status: :failed, message: "error: #{error.class}: #{error.message}")
  end

  # Runs the extraction, stores its outcome and records its event; returns the PdfResults::Extraction::Result.
  # (+profile+: the forced layout profile; nil: the one stored for the PDF, if any)
  def extract(pdf_path, force, profile)
    profile = profile.presence || PdfResults::ScanState.read(pdf_path)&.forced_profile
    # (a profile saved from the review page lands in another process: the worker reloads the registry)
    PdfResults::ProfileRegistry.reload!
    PdfResults::ScanState.start!(pdf_path, { force: }.compact_blank, engine: 'profile', origin: (@origin if auto?), forced_profile: profile)
    result = PdfResults::Extraction.call(pdf_path: pdf_path.to_s, data_root: root, force: force ? true : false, **{ profile: }.compact)
    PdfResults::ScanState.finish_extraction!(pdf_path, result)
    record_event(pdf_path, result)
    result
  end

  # The Data-Fix steps the new extraction changed are dropped and rebuilt (never raises: the extraction stays done).
  def rebuild_data_fix(pdf_path, result)
    args = { lt4_path: result.lt4_path, old_lt4_path: result.backup_path, origin: @origin, season_id: season_of(pdf_path), fin_event_id: @fin_event_id }
    outcome = DataFix::PdfRebuild.call(**args)
    # (another owner holds the build lease: tried again later)
    DataFixPdfRebuildJob.set(wait: DataFixPdfRebuildJob::RETRY_WAIT).perform_later(**args, attempt: 1) if outcome&.refused == :leased
  rescue StandardError => e
    Rails.logger.error("[PdfExtractJob] Data-Fix rebuild of #{File.basename(pdf_path.to_s)} failed: #{e.class}: #{e.message}")
    write_event(pdf_path, 'datafix.pdf_rebuild_failed', 'error', error: "#{e.class}: #{e.message}".truncate(300))
  end

  # After a successful extraction: the Data-Fix rebuild (+rebuild+), then the prepare of the LT4 just written
  # (+prepare_up_to+). Never raises: the extraction stays done.
  def follow_up(pdf_path, result, rebuild, prepare_up_to)
    rebuild_data_fix(pdf_path, result) if rebuild
    return unless prepare_up_to && result.lt4_path.present?

    SeasonBoard::Scheduler.prepare!(season_id: season_of(pdf_path), source_path: result.lt4_path.to_s, origin: :operator, up_to: prepare_up_to.to_i,
                                    stop_if_imported: true, priority: SeasonBoard::Scheduler::CATCH_UP_PRIORITY)
  rescue StandardError => e
    Rails.logger.error("[PdfExtractJob] prepare of #{File.basename(result.lt4_path.to_s)} not queued: #{e.class}: #{e.message}")
  end

  # The season of the run, else the one of the PDF's folder ('pdfs/<season>').
  def season_of(pdf_path) = @season_id || PdfResults::ExtractionPaths.season_folder(Pathname.new(pdf_path.to_s), PdfResults::Extraction::PDF_FOLDER)&.to_i

  def setup(origin, fin_event_id, season_id, pdf_path)
    @origin = ORIGINS.include?(origin.to_s) ? origin.to_s : 'operator'
    @fin_event_id = fin_event_id.to_s.presence
    @season_id = season_id
    @pdf_ref = SeasonBoard::ActivityLog.pdf_ref(pdf_path) if pdf_path.present?
  end

  def auto? = @origin == 'auto'

  def root = Pathname.new(data_dir || Sources.data_root).realpath

  # An automatic run that must not start (+reason+: a 'pipeline_automation.reasons' code): its state is refused (no
  # outcome: a later pass may queue it again), its activity entry failed with the reason.
  def refuse(pdf_path, reason)
    message = I18n.t("pipeline_automation.reasons.#{reason}")
    PdfResults::ScanState.refuse!(pdf_path, reason, message)
    write_event(pdf_path, 'sources.pdf_extract_failed', 'warning', outcome: 'refused', error: message)
    activity(:finish, status: :failed, message:)
  end

  # A DB restore skipped the job (ApplicationJob): an automatic run closes its state and activity entry as refused.
  def skipped_by_db_restore
    args = arguments.first.is_a?(Hash) ? arguments.first.symbolize_keys : {}
    setup(args[:origin], args[:fin_event_id], args[:season_id], args[:pdf_path])
    refuse(args[:pdf_path], 'db_restore') if auto? && args[:pdf_path].present?
  end

  # The SeasonBoard::ActivityLog entry of an automatic run (never raises): :start, or :finish with status and message.
  # (the entry carries the 'pdf' marker of the Scheduler: a result-PDF extraction, never taken for a manifest one)
  def activity(step, status: nil, message: nil)
    return unless auto? && @fin_event_id

    log = SeasonBoard::ActivityLog.new
    if step == :start
      log.start!(@fin_event_id, kind: :extract, origin: :auto, pdf: @pdf_ref)
    else
      log.finish!(@fin_event_id, kind: :extract, status:, message: message.to_s.truncate(200))
    end
  rescue StandardError => e
    Rails.logger.error("[PdfExtractJob] cannot update the activity log: #{e.class}: #{e.message}")
  end

  # The chain goes on (never raises): fresh board summary, board ping, a planner pass (master switch on).
  def after_automatic_run
    SeasonBoard::Snapshot.invalidate!(@season_id) if @season_id
    SeasonBoard::Notifier.ping
    PipelinePlannerJob.enqueue_after(self.class.name)
  rescue StandardError => e
    Rails.logger.warn("[PdfExtractJob] follow-up of the automatic run failed: #{e.class}: #{e.message}")
  end

  def record_event(pdf_path, result)
    return record_failure(pdf_path, result.message, profile: result.profile_id) if result.status == :failed

    report = result.report || {}
    write_event(pdf_path, 'sources.pdf_extract_finished', result.status == :ok ? 'success' : 'warning',
                outcome: result.status.to_s, profile: result.profile_id, message: result.message.to_s.truncate(200),
                pages: report['pages'], events: report['events'], results: report['results'], relays: report['relays'],
                errors: report['errors'], warnings: report['warnings'])
  end

  def record_failure(pdf_path, message, profile: nil)
    write_event(pdf_path, 'sources.pdf_extract_failed', 'error', outcome: 'failed', profile:, error: message.to_s.truncate(200))
  end

  def write_event(pdf_path, kind, level, **data)
    Ops.safely do
      Ops.record_event!(
        kind:, level:, actor: 'job', season_id: File.basename(File.dirname(pdf_path.to_s)).to_i.nonzero?,
        subject_type: 'pdf', subject_key: File.basename(pdf_path.to_s), data: data.merge(origin: @origin).compact.stringify_keys,
        link_path: link_path(pdf_path)
      )
    end
  end

  def link_path(pdf_path)
    relative = Pathname.new(pdf_path.to_s).relative_path_from(root).to_s
    Rails.application.routes.url_helpers.sources_pdf_path(path: relative)
  rescue ArgumentError, SystemCallError
    nil
  end

  def ping
    ActionCable.server.broadcast(AppNotificationsChannel::STREAM, { dom_id: NOTIFY_DOM_ID, html: '' })
  rescue StandardError => e
    Rails.logger.warn("[PdfExtractJob] ping failed: #{e.class}: #{e.message}")
  end
end
