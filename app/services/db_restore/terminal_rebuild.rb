# frozen_string_literal: true

module DbRestore
  #
  # = DbRestore::TerminalRebuild
  #
  # bin/rails db_restore:rebuild: the operator's whole "fresh copy of production" routine in one terminal command,
  # through the guided restore's own code (docs/db_restore.md, "Terminal command"):
  # 1. the wizard's checks (DbRestore::Preconditions, stage :entry): refused = nothing fetched, nothing touched;
  # 2. the dump: fetched (DbRestore::DumpFetcher: cap db:dump + get, named after the last applied Outbox script) or,
  #    with from=, an existing one (a path, or a name in the dump folders of DbRestore::DumpCatalog);
  # 3. an Ops::RestoreRun in mode 'command', the dump inspected (DbRestore::DumpInspector);
  # 4. the summary and one "Proceed? [y/N]" (yes=1 skips it; no answer = no);
  # 5. the safety snapshot only with snapshot=1;
  # 6. confirmation (lock, queues paused), then DbRestore::Restorer in mode 'load' inline in this process: load,
  #    post-steps (API URL and token kept, remote writes older than the dump covered, DB sync check);
  # 7. the outcome: covered remote writes, pending migrations, DB sync verdict and reasons; on failure or Ctrl-C,
  #    the recovery commands.
  # A Ctrl-C or an error before the load closes the run (cancelled / failed: lock released, queues resumed), so the
  # next rebuild is not refused; after the drop the run stays interrupted and resume=1 loads its dump again
  # (DbRestore::Restorer mode 'resume', with the sign-in token captured the first time).
  # Prints in English (like the other db_restore tasks); the run's log lines are printed as they are written.
  #
  # == Usage
  #   exit(DbRestore::TerminalRebuild.new(env: ENV).call)   # 0 finished, 1 refused/failed/cancelled, 130 Ctrl-C
  #   DbRestore::TerminalRebuild.new(env: { 'resume' => '1' }).call   # finishes the interrupted run
  #
  class TerminalRebuild # rubocop:disable Metrics/ClassLength
    PROGRESS_URL_OPTIONS = { host: 'localhost', port: 3000 }.freeze

    # == Params
    # - env: the task options ('from', 'yes', 'discard_reviews', 'snapshot', 'resume'; '1' = on); out / input: the terminal;
    # - target, queues, fetcher (nil = DbRestore::DumpFetcher.new(out:), built only when needed), catalog,
    #   inspector, snapshot_class, restorer_class: collaborators.
    # rubocop:disable-next Metrics/ParameterLists
    def initialize(env: ENV, out: $stdout, input: $stdin, target: DbRestore::Target.current, queues: DbRestore::Queues.new,
                   fetcher: nil, catalog: DbRestore::DumpCatalog.new, inspector: DbRestore::DumpInspector,
                   snapshot_class: DbRestore::Snapshot, restorer_class: DbRestore::Restorer)
      @env = env.to_h
      @out = out
      @input = input
      @target = target
      @queues = queues
      @fetcher = fetcher
      @catalog = catalog
      @inspector = inspector
      @snapshot_class = snapshot_class
      @restorer_class = restorer_class
    end

    # Returns the exit status (0, 1 or 130).
    def call
      I18n.with_locale(:en) { run_steps }
    end

    private

    attr_reader :out, :run

    def option?(key) = @env[key].to_s == '1'

    def run_steps
      return resume! if option?('resume')
      return 1 unless checks_passed?

      path = dump_path
      return 1 unless path

      @run = create_run(path)
      return 1 unless inspected?(path)

      print_summary
      return cancel! unless proceed?
      return 1 unless snapshot_taken?

      confirm_and_load!
      report
    rescue Interrupt
      interrupted
    rescue StandardError => e
      crashed(e)
    end

    # resume=1: the interrupted (or stalled) run holding the lock loads its dump again, then the post-steps.
    def resume!
      @run = DbRestore::Lock.current_run
      unless run&.needs_operator?
        out.puts("Refused: no interrupted restore to resume (see 'bin/rails db_restore:status').")
        return 1
      end

      out.puts("Resuming run ##{run.id}: loading #{run.dump_basename} again, then the post-steps...")
      load_with!(mode: 'resume')
      report
    end

    # -- 1. checks ---------------------------------------------------------------------------------------------

    def checks_passed?
      result = DbRestore::Preconditions.new(confirmations: { 'discard_reviews' => option?('discard_reviews') },
                                            target: @target, queues: @queues).call(stage: :entry)
      return true if result.allowed?

      out.puts('Refused:')
      result.messages.each { |message| out.puts("  - #{message}") }
      false
    end

    # -- 2. dump -----------------------------------------------------------------------------------------------

    def dump_path
      from = @env['from'].to_s.strip
      return existing_dump(from) if from.present?

      fetch_dump
    rescue DbRestore::Refused, DbRestore::CommandFailed => e
      out.puts("Failed: #{e.message}")
      nil
    end

    # Fetches a fresh dump, recorded in DbRestore::FetchState (shown by the DB sync page, which refuses a second fetch
    # meanwhile, and vice versa). A failure or a Ctrl-C marks the record failed, then goes on as before.
    def fetch_dump
      @fetch_id = start_fetch
      return refuse_fetch unless @fetch_id

      path = (@fetcher || DbRestore::DumpFetcher.new(out: DbRestore::FetchState.activity_out(out, id: @fetch_id))).call
      DbRestore::FetchState.finish!(path, id: @fetch_id)
      path
    rescue StandardError, Interrupt => e
      Ops.safely { DbRestore::FetchState.fail!(fetch_error(e), id: @fetch_id) } if @fetch_id
      raise
    end

    # The id of the fetch recorded for this command, or nil when another fetch runs.
    def start_fetch
      DbRestore::FetchState.start!(via: 'terminal').id
    rescue DbRestore::Refused
      nil
    end

    def refuse_fetch
      state = DbRestore::FetchState.current
      where = state&.via == 'terminal' ? 'by another db_restore:rebuild' : 'from the DB sync page'
      since = state&.started_at ? state.started_at.localtime.strftime('%H:%M') : '?'
      out.puts("Refused: a production dump is being fetched (#{where} since #{since}): wait for it, " \
               'or load an existing dump with from=<name>.')
      nil
    end

    def fetch_error(error)
      return I18n.t('db_restore.errors.interrupted') if error.is_a?(Interrupt)
      return error.message if error.is_a?(DbRestore::Refused) || error.is_a?(DbRestore::CommandFailed)

      DbRestore.scrub("#{error.class}: #{error.message}")
    end

    # +from+ as a file path, else as a dump name (with or without '.sql.bz2') in the dump folders.
    def existing_dump(from)
      return File.expand_path(from) if File.file?(from)

      candidates = @catalog.dirs.flat_map { |dir| [File.join(dir, from), File.join(dir, "#{from}#{DumpFetcher::EXTENSION}")] }
      found = candidates.find { |path| File.file?(path) }
      out.puts("Refused: dump '#{from}' not found in #{@catalog.dirs.join(', ')}") unless found
      found
    end

    # -- 3. run + inspection -----------------------------------------------------------------------------------

    def create_run(path)
      Ops::RestoreRun.create!(
        status: 'inspecting', step: 'inspect', mode: 'command', user_id: credentials.user_id, dump_path: path,
        dump_bytes: File.size(path), target_database: @target.database,
        confirmations: { 'discard_reviews' => option?('discard_reviews'), 'skip_snapshot' => !option?('snapshot'), 'via' => 'rake' }
      )
    end

    def credentials
      @credentials ||= Ops::BackgroundCredentials.new
    end

    def inspected?(path)
      out.puts("- Inspecting #{File.basename(path)}...")
      run.store_inspection!(@inspector.call(path))
      return true if run.ready?

      out.puts("Inspection failed: #{run.error}")
      false
    end

    # -- 4. summary + prompt -----------------------------------------------------------------------------------

    def print_summary
      taken = run.dump_taken_at ? " (taken #{run.dump_taken_at.utc.strftime('%Y-%m-%d %H:%M')} UTC)" : ''
      out.puts("Dump....: #{run.dump_basename}#{taken}")
      out.puts("Target..: #{run.target_database}")
      out.puts("Sign-in.: #{sign_in_text}")
      inspection_warnings.each { |text| out.puts("Warning.: #{text}") }
    end

    def sign_in_text
      case credentials.status
      when :valid then "kept (user ##{credentials.user_id})"
      when :expired then 'the admin token has expired: sign in again after the load'
      else 'no admin token to keep: sign in again after the load'
      end
    end

    def inspection_warnings
      Array(run.inspection_value('warnings')).map do |warning|
        I18n.t("db_restore.inspection.warnings.#{warning['code']}", detail: warning['detail'].to_s, count: warning['count'].to_i,
                                                                    default: warning['code'].to_s)
      end
    end

    def proceed?
      return true if option?('yes')

      out.print('Proceed? [y/N] ')
      out.flush
      @input.gets.to_s.strip.casecmp?('y')
    end

    def cancel!
      run.update!(status: 'cancelled', step: 'cancelled', finished_at: Time.current)
      out.puts('Cancelled: nothing changed.')
      1
    end

    # -- 5. snapshot -------------------------------------------------------------------------------------------

    def snapshot_taken?
      return true unless option?('snapshot')

      run.update!(status: 'snapshotting', step: 'snapshot')
      path = @snapshot_class.new(run:, target: @target).call
      run.update!(status: 'ready', step: 'snapshot_done')
      out.puts("- Safety snapshot: #{path}")
      true
    rescue DbRestore::Refused, DbRestore::CommandFailed => e
      run.update!(status: 'failed', step: 'snapshot_failed', error_text: e.message, finished_at: Time.current)
      out.puts("Failed: #{e.message}")
      false
    end

    # -- 6. confirmation + load --------------------------------------------------------------------------------

    def confirm_and_load!
      run.confirm!(mode: 'command', confirmations: { 'api_url_choice' => 'keep', 'confirmed_by' => credentials.user_id,
                                                     'confirmed_at' => Time.current.utc.iso8601, 'confirmed_via' => 'rake' })
      # (Paused right away, as the wizard does: a job claimed while the lock is held would be skipped.)
      paused = @queues.pause!(DbRestore::PAUSED_QUEUES)
      run.update!(preserved: run.preserved.to_h.merge('paused_queues' => paused))
      out.puts("Progress page: #{progress_url}")
      load_with!(mode: 'load')
    end

    def load_with!(mode:)
      run.log_listener = ->(line) { out.puts("  #{line}") }
      @restorer_class.new(run:, mode:, target: @target, queues: @queues).call
    end

    def progress_url
      Rails.application.routes.url_helpers.db_restore_url(run, token: run.issue_token!, **PROGRESS_URL_OPTIONS)
    end

    # -- 7. outcome --------------------------------------------------------------------------------------------

    def report
      run.reload
      return failed unless run.finished?

      outcome = run.outcome.to_h
      out.puts("Done: #{run.target_database} restored from #{run.dump_basename}.")
      print_covered(outcome['remote_writes_covered_until'])
      print_pending(Array(outcome['pending_migrations']))
      print_drift(outcome)
      0
    end

    def print_drift(outcome)
      out.puts("DB sync: #{outcome['drift_verdict'].presence || 'not checked'}")
      fingerprint_reasons(outcome['db_fingerprint_id']).each { |text| out.puts("  - #{text}") }
    end

    def print_covered(value)
      time = value.present? ? Time.zone.parse(value.to_s) : nil
      out.puts("Remote writes covered until #{time.utc.strftime('%Y-%m-%d %H:%M')} UTC") if time
    end

    def print_pending(versions)
      return if versions.empty?

      out.puts("Pending engine migrations (#{versions.size}): #{versions.first(10).join(', ')}. Run them from goggles_main, then restart admin2:")
      out.puts("  #{DbRestore::TerminalCommand.migrate}")
    end

    def fingerprint_reasons(id)
      fingerprint = id.present? ? Ops::DbFingerprint.find_by(id:) : nil
      fingerprint ? fingerprint.reason_list.map { |reason| Drift::ReasonText.call(reason) } : []
    end

    def failed
      out.puts("Failed: #{run.error}")
      print_recovery
      1
    end

    def interrupted
      out.puts(run ? 'Interrupted (Ctrl-C).' : 'Interrupted: nothing changed.')
      close_unloaded_run!(status: 'cancelled', message: I18n.t('db_restore.errors.interrupted')) if run
      print_recovery if run
      130
    end

    def crashed(error)
      message = "#{error.class}: #{error.message}"
      out.puts("Failed: #{run ? run.scrub(message) : DbRestore.scrub(message)}")
      close_unloaded_run!(status: 'failed', message:) if run
      print_recovery if run
      1
    end

    # A run stopped before the Restorer claimed it (MySQL untouched) is closed, so that the next rebuild is not refused
    # as "another run is open": a confirmed one also releases the lock, then resumes the queues it paused.
    def close_unloaded_run!(status:, message:)
      run.reload
      if run.preparing?
        run.update!(status:, step: status, error_text: message, finished_at: Time.current)
      elsif run.confirmed?
        run.update!(status: 'failed', step: 'failed', error_text: message, finished_at: Time.current)
        DbRestore::Lock.release!(run)
        @queues.resume!(run.preserved.to_h['paused_queues'])
      else
        return # (claimed by the Restorer: it recorded the outcome itself)
      end
      run.append_log!(I18n.t('db_restore.log.failed', error: message.truncate(300)))
    end

    def print_recovery
      run.reload
      if run.finished?
        out.puts("The restore itself finished: see its result page (#{run.dump_basename}).")
      elsif run.terminal?
        retry_text = "Nothing was loaded: run 'bin/rails db_restore:rebuild from=#{run.dump_rebuild_name}' to try again."
        out.puts(run.cancelled? ? 'Cancelled: nothing changed.' : retry_text)
      elsif DbRestore::Lock.current_run == run
        print_resume_recovery
      else
        out.puts("The restore was interrupted after the lock was released: the DB is loaded; check it with 'Check now' on /db_sync.")
      end
    end

    def print_resume_recovery
      out.puts("The restore lock is still held (every page answers 'restore in progress'). To finish it:")
      out.puts("  - bin/rails db_restore:rebuild resume=1   (loads #{run.dump_basename} again, then the post-steps; your sign-in is kept),")
      out.puts('    or "Resume from load" on the progress page printed above;')
      out.puts("  - last resort: bin/rails db_restore:abandon database=#{run.target_database}, then")
      out.puts("    #{DbRestore::TerminalCommand.rebuild(run.dump_path)}")
      out.puts('    then sign in again and Acknowledge the remote writes on /db_sync.')
    end
  end
end
