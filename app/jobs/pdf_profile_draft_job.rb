# frozen_string_literal: true

#
# = PdfProfileDraftJob
#
# Drafts a layout profile for a result PDF that no profile matches (PdfResults::ProfileDraftRun: the deterministic
# draft, then the LLM proposal when an engine is asked, each judged by running the real extraction), stores the outcome
# in the ops DB (PdfResults::ProfileDraftState, Ops::Snapshot 'pdf_profile_draft:<sha1>'), records an ops event
# ('sources.pdf_profile_draft_finished' / 'sources.pdf_profile_draft_failed') and pings the open PDF pages
# (AppNotificationsChannel, the DOM id of PdfScanJob). Nothing is saved: the operator reviews the draft and saves it
# from the profile review page.
#
# Queue: 'background' when an LLM engine is asked (a call can take minutes, like ManifestExtractJob), else 'pipeline'
# (a few seconds); priority 10 on both (a queued commit, priority 0, runs first). Enqueued only by
# Sources::PdfProfilesController (an operator click). Never raises (no retries): a failure is stored on the state.
#
class PdfProfileDraftJob < ApplicationJob
  LLM_ENGINES = PdfResults::ProfileDraftRun::ENGINES

  queue_as do
    options = arguments.first.is_a?(Hash) ? arguments.first : {}
    LLM_ENGINES.include?((options[:engine] || options['engine']).to_s) ? :background : :pipeline
  end
  queue_with_priority 10

  NOTIFY_DOM_ID = PdfScanJob::NOTIFY_DOM_ID

  # Base 'crawler/data' folder (nil: Sources.data_root), for the link of the event.
  class_attribute :data_dir, default: nil

  # - pdf_path: the PDF; engine: 'devin', 'ollama' or 'none'; id: the proposed profile id (nil: from the file name).
  def perform(pdf_path:, engine: 'none', id: nil)
    id = id.presence || PdfResults::ProfileDraftRun.suggested_id(pdf_path)
    PdfResults::ProfileRegistry.reload!
    PdfResults::ProfileDraftState.start!(pdf_path, engine:, id:)
    outcome = PdfResults::ProfileDraftRun.call(pdf_path:, id:, engine:)
    PdfResults::ProfileDraftState.finish!(pdf_path, outcome)
    record_event(pdf_path, outcome)
  rescue StandardError => e
    Rails.logger.error("[PdfProfileDraftJob] #{File.basename(pdf_path.to_s)}: #{e.class}: #{e.message}")
    PdfResults::ProfileDraftState.fail!(pdf_path, "#{e.class}: #{e.message}")
    write_event(pdf_path, 'sources.pdf_profile_draft_failed', 'error', engine: engine.to_s, error: e.message.to_s.truncate(200))
  ensure
    ping
  end

  private

  def record_event(pdf_path, outcome)
    llm = outcome['llm']
    level = llm && %w[ok corrected].exclude?(llm['status']) ? 'warning' : 'success'
    write_event(pdf_path, 'sources.pdf_profile_draft_finished', level,
                engine: outcome['engine'], winner: outcome['winner'], id: outcome['id'],
                draft_score: outcome.dig('draft', 'trial', 'score'), llm_score: llm&.dig('trial', 'score'),
                llm_status: llm&.dig('status'), llm_message: llm&.dig('message').to_s.truncate(200).presence)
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
    root = Pathname.new(data_dir || Sources.data_root).realpath
    relative = Pathname.new(pdf_path.to_s).relative_path_from(root).to_s
    Rails.application.routes.url_helpers.sources_pdf_profile_path(path: relative)
  rescue ArgumentError, SystemCallError
    nil
  end

  def ping
    ActionCable.server.broadcast(AppNotificationsChannel::STREAM, { dom_id: NOTIFY_DOM_ID, html: '' })
  rescue StandardError => e
    Rails.logger.warn("[PdfProfileDraftJob] ping failed: #{e.class}: #{e.message}")
  end
end
