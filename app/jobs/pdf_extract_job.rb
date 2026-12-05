# frozen_string_literal: true

#
# = PdfExtractJob
#
# Extracts one result PDF with the profile engine (PdfResults::Extraction: word geometry, layout profile, LT4 file
# '<base>-lt4.json' in 'results.new/<season>') in the background and stores the outcome in the ops DB
# (PdfResults::ScanState, engine 'profile', Ops::Snapshot 'pdf_scan:<sha1>', the key of the legacy scan: the two share
# the "already pending" refusal), pinging the open PDF page (AppNotificationsChannel, DOM id NOTIFY_DOM_ID, the one of
# PdfScanJob) and recording an ops event ('sources.pdf_extract_finished' / 'sources.pdf_extract_failed').
#
# Runs on the 'pipeline' worker with priority 10 (a queued commit, priority 0, runs first). Enqueued only by
# Sources::PdfsController (an operator click); never by a commit or push path. Never raises (no retries): a failure is
# stored on the state.
#
class PdfExtractJob < ApplicationJob
  queue_as :pipeline
  queue_with_priority 10

  # Ping of the PDF pages (the same as PdfScanJob: the page reloads its frames on it).
  NOTIFY_DOM_ID = PdfScanJob::NOTIFY_DOM_ID

  # Base 'crawler/data' folder (nil: Sources.data_root).
  class_attribute :data_dir, default: nil

  # - pdf_path: the PDF (a real path in 'pdfs/<season>'); force: replace the LT4 of a previous extraction (backed up).
  def perform(pdf_path:, force: false)
    # (a profile saved from the review page lands in another process: the worker reloads the registry)
    PdfResults::ProfileRegistry.reload!
    PdfResults::ScanState.start!(pdf_path, { force: }.compact_blank, engine: 'profile')
    result = PdfResults::Extraction.call(pdf_path: pdf_path.to_s, data_root: root, force: force ? true : false)
    PdfResults::ScanState.finish_extraction!(pdf_path, result)
    record_event(pdf_path, result)
  rescue StandardError => e
    Rails.logger.error("[PdfExtractJob] #{File.basename(pdf_path.to_s)}: #{e.class}: #{e.message}")
    PdfResults::ScanState.fail!(pdf_path, "#{e.class}: #{e.message}")
    record_failure(pdf_path, e.message)
  ensure
    ping
  end

  private

  def root
    Pathname.new(data_dir || Sources.data_root).realpath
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
        subject_type: 'pdf', subject_key: File.basename(pdf_path.to_s), data: data.compact.stringify_keys, link_path: link_path(pdf_path)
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
