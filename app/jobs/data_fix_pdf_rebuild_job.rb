# frozen_string_literal: true

#
# = DataFixPdfRebuildJob
#
# Tries again the Data-Fix rebuild that follows a re-extraction of a result PDF (DataFix::PdfRebuild, see
# PdfExtractJob with +rebuild+) when it was refused because another owner held the build lease of the source (an
# interactive step build, a prepare): every RETRY_WAIT, at most MAX_ATTEMPTS times; then (or on an error) records
# 'datafix.pdf_rebuild_failed': the steps of the source show as stale and the operator rebuilds them. The backup of
# the replaced LT4 (+old_lt4_path+, a '.orig' file) stays on disk, so the comparison is the same at every attempt.
#
# Runs on the 'pipeline' worker with priority 10 (a queued commit goes first). Never raises (no retries but its own).
#
class DataFixPdfRebuildJob < ApplicationJob
  queue_as :pipeline
  queue_with_priority 10

  MAX_ATTEMPTS = 10
  RETRY_WAIT = 1.minute

  def perform(lt4_path:, old_lt4_path:, origin:, season_id:, fin_event_id: nil, attempt: 1) # rubocop:disable Metrics/ParameterLists
    args = { lt4_path:, old_lt4_path:, origin:, season_id:, fin_event_id: }
    result = DataFix::PdfRebuild.call(**args)
    return unless result&.refused == :leased
    return self.class.set(wait: RETRY_WAIT).perform_later(**args, attempt: attempt + 1) if attempt < MAX_ATTEMPTS

    record_failure(args, "the source stayed busy (build lease held by another owner) for #{attempt} attempts")
  rescue StandardError => e
    record_failure(args, "#{e.class}: #{e.message}")
  end

  private

  def record_failure(args, message)
    Rails.logger.error("[DataFixPdfRebuildJob] #{File.basename(args[:lt4_path].to_s)}: #{message}")
    Ops.record_event!(kind: 'datafix.pdf_rebuild_failed', level: 'error', actor: 'job', season_id: args[:season_id],
                      subject_type: 'source', subject_key: args[:lt4_path].to_s,
                      data: { 'error' => message.truncate(300), 'origin' => args[:origin] }.compact)
  end
end
