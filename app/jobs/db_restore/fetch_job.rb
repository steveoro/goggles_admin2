# frozen_string_literal: true

module DbRestore
  #
  # = DbRestore::FetchJob
  #
  # "Fetch production dump" of the DB sync page: runs DbRestore::DumpFetcher (cap db:dump + db:dump[get] in
  # goggles_main, numbered rename, development.sql.bz2 copy) with DbRestore::CommandCapture (no terminal: no input,
  # 20-minute timeout per command, output tail), then records the outcome in DbRestore::FetchState, logs an event and
  # pings the open pages (Drift::Notifier: the DB sync frame and the top-bar pills reload). Never touches MySQL.
  # Acts only on the running fetch it was queued for (+fetch_id+: a stale job, or one whose fetch was taken as lost and
  # replaced, does nothing), and starts cap once: a job finding its fetch already started (re-run after a server restart,
  # Solid Queue releasing the claimed job) fails it instead, since the first dump may still be running on the server.
  # No retries; never raises.
  #
  class FetchJob < ApplicationJob
    queue_as :maintenance

    def perform(fetch_id:)
      @fetch_id = fetch_id.to_s
      state = DbRestore::FetchState.current
      return unless state&.running? && state.id == @fetch_id
      return DbRestore::FetchState.fail!(I18n.t('db_sync.fetch.restarted'), id: @fetch_id) if state.job_started_at

      DbRestore::FetchState.mark_job_started!(id: @fetch_id)
      capture = DbRestore::CommandCapture.new(on_activity: -> { DbRestore::FetchState.touch!(id: @fetch_id) })
      path = DbRestore::DumpFetcher.new(runner: capture, out: capture).call
      DbRestore::FetchState.finish!(path, id: @fetch_id)
      Ops.record_event!(kind: 'db_restore.fetched', data: { dump: File.basename(path) })
    rescue StandardError => e
      record_failure(e, capture)
    ensure
      Drift::Notifier.ping
    end

    private

    def record_failure(error, capture)
      message = case error
                when DbRestore::Refused, DbRestore::CommandFailed then error.message
                else "#{error.class}: #{error.message}"
                end
      message = DbRestore.scrub(message)
      Rails.logger.error("[DbRestore::FetchJob] #{message}")
      # (without the output when it cannot be stored: the failure itself must be)
      Ops.safely { DbRestore::FetchState.fail!(message, id: @fetch_id, output: capture&.tail || []) } ||
        Ops.safely { DbRestore::FetchState.fail!(message, id: @fetch_id) }
      Ops.record_event!(kind: 'db_restore.fetch_failed', level: 'error', data: { error: message.truncate(300) })
    end

    # A DB restore dropped the job: its fetch never ran.
    def skipped_by_db_restore
      fetch_id = arguments.first.to_h.with_indifferent_access[:fetch_id].to_s
      DbRestore::FetchState.fail!(I18n.t('db_sync.fetch.skipped'), id: fetch_id) if DbRestore::FetchState.current&.running?
    end
  end
end
