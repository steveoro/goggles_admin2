# frozen_string_literal: true

module DataFix
  # CommitsController: Phase 6 commit summary, the Commit click (queues DataFixCommitJob) and the archive retry;
  # (plan phase E) the correction gate card (#gate) and the commit rehearsal (#rehearse_commit, #rehearsal,
  # #rehearsal_sql).
  #
  # The commit itself runs in DataFixCommitJob (DataFix::CommitRunner) on the 'pipeline' worker; its outcome is
  # stored in an Ops::CommitReport, shown (and reopenable) by DataFix::CommitReportsController#show.
  # #enqueue_commit_job is the ONLY enqueue site of DataFixCommitJob (spec-asserted), called by two operator clicks:
  # #commit_phase6 and #rehearse_commit (a rehearsal: rolled back, see DataFix::CommitRehearsal).
  class CommitsController < BaseController
    # (retry_archive takes the archived source path as is: no working-copy resolution)
    skip_before_action :set_source_path, only: :retry_archive

    # GET data_fix/commit_summary?file_path=: how the meeting was matched, existing / new counts per entity, the new
    # teams and swimmers, a fresh preflight, the guards, the correction gate card (lazy frame, #gate), the optional
    # commit rehearsal and one Commit button (same POST as the Step 5 button).
    # Like Step 5, it first builds a missing (or repairs a malformed / pre-v4) individual-result overwrite block
    # (BaseController#review_overwrite_block), so that the summary and the commit see the corrections.
    def summary
      if pipeline.phase_exists?(5)
        review_overwrite_block(pipeline.phase_meta(5)['individual_result_overwrite'])
        review_overwrite_block(pipeline.phase_meta(5)[DataFix::OverwriteMetadata::RELAY_META_KEY], key: DataFix::OverwriteMetadata::RELAY_META_KEY)
        pipeline.reload!
      end
      load_summary
      render 'data_fix/commit_summary'
    end

    # POST data_fix/commit_phase6 (Commit button of the summary and of Step 5): overwrite confirmation, synchronous
    # gates, guards (DataFix::Guards: block => refused, warn => the summary asks for the acknowledgement) and
    # preflight; then creates the queued Ops::CommitReport, enqueues DataFixCommitJob and opens the report.
    def commit_phase6
      file_path = @file_path
      source_path = @source_path

      phase5_path = source_resolver.default_phase_path_for(source_path, 5)
      # (a malformed block reads as none here: the preflight below refuses it as 'overwrite_snapshot_invalid')
      overwrite_meta = DataFix::OverwriteMetadata.readable_overwrite(DataFix::OverwriteMetadata.stored_overwrite(phase5_path)) || {}
      overwrite_candidates = Array(overwrite_meta.dig('snapshot', 'candidates'))
      purge_count = DataFix::OverwriteMetadata.purge_enabled?(overwrite_meta) ? overwrite_candidates.count { |candidate| candidate['action'] == 'delete' } : 0
      purge_count += relay_purge_count(phase5_path)
      if purge_count.positive? && params[:purge_ack].to_s != '1'
        flash[:alert] = I18n.t('data_import.data_fix.individual_result_purge_confirmation_required', count: purge_count)
        redirect_to(data_fix_commit_summary_path(file_path: source_path)) && return
      end

      # (plan phase E) a failed correction gate needs its own confirmation, checked here
      gate = DataFix::CorrectionGate.cached(pipeline:)
      gate_ack = params[:gate_ack].to_s == '1'
      if gate.fail? && !gate_ack
        flash[:alert] = I18n.t('data_fix_gate.commit.ack_required', count: gate.failed_checks.size)
        redirect_to(data_fix_commit_summary_path(file_path: source_path)) && return
      end

      runner = DataFix::CommitRunner.new(source_path:, file_path:, source_resolver:)
      if (refusal = runner.precheck)
        flash[refusal.flash_key] = refusal.message
        redirect_to(step_path_for(refusal.step, file_path:, **refusal.step_params)) && return
      end

      unless Ops.available?
        flash[:error] = I18n.t('data_fix.commit.refused_ops')
        redirect_to(data_fix_commit_summary_path(file_path: source_path)) && return
      end

      acknowledged = params[:drift_ack].to_s == '1'
      @guards = DataFix::Guards.check(:commit, acknowledged:)
      if @guards.block?
        flash[:error] = I18n.t('data_fix.commit.refused_guard', reason: @guards.message)
        redirect_to(data_fix_commit_summary_path(file_path: source_path, guard: 'block')) && return
      end
      return render_summary(:unprocessable_content) if @guards.needs_acknowledgement?

      preflight = Import::CommitPreflight.new(pipeline:, **confirmations).call
      unless preflight.ok?
        flash.now[:error] = I18n.t('data_fix.commit.refused_preflight')
        return render_summary(:unprocessable_content, preflight:)
      end

      # (Ops.safely retries once on a busy SQLite DB)
      # (the failed check keys are kept for the commit report line)
      gate_record = gate.to_h.slice('status', 'computed_at').merge('acknowledged' => gate_ack, 'failed_checks' => gate.failed_checks.pluck('key'))
      report = Ops.safely { create_report!(source_path:, file_path:, preflight:, acknowledged:, gate: gate_record) }
      unless report
        flash[:error] = I18n.t('data_fix.commit.not_queued', error: 'ops DB busy')
        redirect_to(data_fix_commit_summary_path(file_path: source_path)) && return
      end

      enqueue_commit!(report)
      redirect_to(data_fix_commit_report_path(report))
    end

    # POST data_fix/refresh_matches (commit summary): re-resolves the nil-id teams and swimmers against the local DB
    # (DataFix::Pipeline#refresh_new_entities!), then shows the summary again.
    def refresh_matches
      counts = pipeline.refresh_new_entities!
      redirect_to(data_fix_commit_summary_path(file_path: @source_path),
                  notice: I18n.t('data_fix.pipeline.matches_refreshed', teams: counts[:teams], swimmers: counts[:swimmers]))
    rescue DataFix::Pipeline::LeaseBusyError
      redirect_to(data_fix_commit_summary_path(file_path: @source_path), flash: { warning: I18n.t('data_fix.pipeline.lease_busy') })
    end

    # GET data_fix/commit_gate?file_path= (lazy frame of the summary; refresh=1 recomputes): the correction gate card
    # (DataFix::CorrectionGate, cached in the ops DB by the fingerprint of its inputs). Writes no file nor DB row.
    def gate
      result = DataFix::CorrectionGate.cached(pipeline:, refresh: params[:refresh].to_s == '1')
      render(partial: 'data_fix/commit_summary/gate', locals: { gate: result, file_path: @file_path })
    end

    # POST data_fix/rehearse_commit (operator click on the summary): the synchronous gates of the Commit click (precheck,
    # ops DB, guards with the drift acknowledgement), then the queued request (DataFix::CommitRehearsal) and
    # DataFixCommitJob with +rehearsal_source:+, which runs the commit path and rolls it back. Commits nothing.
    def rehearse_commit
      refusal = DataFix::CommitRunner.new(source_path: @source_path, file_path: @file_path, source_resolver:).precheck
      return redirect_to_summary(refusal.flash_key => refusal.message) if refusal
      return redirect_to_summary(error: I18n.t('data_fix_gate.rehearsal.refused_ops')) unless Ops.available?

      drift_ack = params[:drift_ack].to_s == '1'
      guards = DataFix::Guards.check(:commit, acknowledged: drift_ack)
      return redirect_to_summary(error: I18n.t('data_fix.commit.refused_guard', reason: guards.message)) unless guards.allowed?

      rehearsal = DataFix::CommitRehearsal.request!(source_path: @source_path, file_path: @file_path, user_id: current_user.id, drift_ack:,
                                                    **confirmations)
      return redirect_to_summary(warning: I18n.t('data_fix_gate.rehearsal.busy')) unless rehearsal

      enqueue_rehearsal!(rehearsal)
      redirect_to_summary(notice: I18n.t('data_fix_gate.rehearsal.queued'))
    end

    # GET data_fix/commit_rehearsal?file_path= (frame of the summary, loading itself once and polled while a rehearsal is
    # pending): the last rehearsal of the source, with the acknowledgements a new one needs (checked only when the
    # button is enabled).
    def rehearsal
      last = DataFix::CommitRehearsal.for(@source_path)
      unless last.pending?
        guards = DataFix::Guards.check(:commit)
        preflight = Import::CommitPreflight.new(pipeline:).call
      end
      render(partial: 'data_fix/commit_summary/rehearsal', locals: { rehearsal: last, file_path: @file_path, guards:, preflight: })
    end

    # GET data_fix/commit_rehearsal_sql?file_path=: the SQL text of the last rehearsal (a download, for reading only).
    def rehearsal_sql
      sql = DataFix::CommitRehearsal.for(@source_path).sql
      return head(:not_found) if sql.blank?

      send_data(sql, filename: "#{File.basename(@source_path, '.json')}-rehearsal.sql", type: 'text/plain; charset=utf-8', disposition: 'attachment')
    end

    # Phase 6, "committed, archiving failed": runs the archiving step again (idempotent: moves only the files still
    # in results.new, purges the staging rows left, appends the log section), updates the report and shows it again.
    # Never commits anything.
    def retry_archive
      source_path = params[:file_path].to_s
      unless retryable_source?(source_path)
        flash[:warning] = I18n.t('data_import.errors.invalid_request')
        redirect_to(sources_results_path) && return
      end

      report = retry_report_for(source_path)
      outcome = DataFix::CommitRunner.new(source_path:).retry_archive!
      report&.finish!(status: outcome[:commit_state], archive_error: outcome[:archive_error], done_dir: outcome[:done_dir],
                      season_id: outcome[:season_id].is_a?(Integer) ? outcome[:season_id] : report.season_id)
      redirect_to(report ? data_fix_commit_report_path(report) : sources_results_path)
    end

    private

    # The stored relays the commit deletes: the relay block's 'delete' actions while its Purge switch is on.
    def relay_purge_count(phase5_path)
      key = DataFix::OverwriteMetadata::RELAY_META_KEY
      block = DataFix::OverwriteMetadata.readable_overwrite(DataFix::OverwriteMetadata.stored_overwrite(phase5_path, key:), key:) || {}
      return 0 unless DataFix::OverwriteMetadata.purge_enabled?(block)

      Array(block.dig('snapshot', 'candidates')).count { |candidate| candidate['action'] == 'delete' }
    end

    # The preflight errors the operator confirmed on the summary ({ create_anyway:, relays_ack: }).
    def confirmations = Import::CommitPreflight.confirmations(params)

    def load_summary(preflight: nil)
      @summary = pipeline.summary
      @preflight = preflight || Import::CommitPreflight.new(pipeline:, **confirmations).call
      @guards ||= DataFix::Guards.check(:commit, acknowledged: params[:drift_ack].to_s == '1')
      @commit_summary = DataFix::CommitSummary.new(pipeline:, summary: @summary)
      @ops_available = Ops.available?
      @guard_blocked = params[:guard] == 'block' || @guards.block?
      @rehearsal = DataFix::CommitRehearsal.for(@source_path)
    end

    def render_summary(status, preflight: nil)
      load_summary(preflight:)
      render('data_fix/commit_summary', status:)
    end

    def step_path_for(step, file_path:, **extra)
      case step
      when 1 then review_sessions_path(file_path:, phase_v2: 1, **extra)
      else review_results_path(file_path:, phase5_v2: 1, **extra)
      end
    end

    def create_report!(source_path:, file_path:, preflight:, acknowledged:, gate: nil)
      Ops::CommitReport.create!(
        pipeline_source: pipeline.source_row, season_id: Ops::PipelineSource.season_id_for(source_path).nonzero?,
        source_base: pipeline.base, source_path:, status: 'queued', requested_by_user_id: current_user.id,
        requested_at: Time.current,
        preflight: preflight.to_h.merge('drift_ack' => acknowledged, **confirmations.stringify_keys, 'file_path' => file_path,
                                        'guards' => @guards.to_h, 'correction_gate' => gate),
        summary: DataFix::CommitSummary.new(pipeline:, summary: pipeline.summary).to_h
      )
    end

    # The ONLY enqueue site of DataFixCommitJob (an operator click): a commit (+commit_report_id:+, #commit_phase6) or
    # a rehearsal (+rehearsal_source:+, #rehearse_commit).
    def enqueue_commit_job(**arguments) = DataFixCommitJob.perform_later(**arguments)

    def enqueue_commit!(report)
      job = enqueue_commit_job(commit_report_id: report.id)
      if job
        report.update_column(:job_id, job.job_id) # rubocop:disable Rails/SkipsModelValidations
      else
        report.refuse!(I18n.t('data_fix.commit.not_queued', error: 'enqueue refused'))
      end
    rescue StandardError => e
      report.refuse!(I18n.t('data_fix.commit.not_queued', error: "#{e.class}: #{e.message}"))
    end

    # A rehearsal (rolled back) on the commit job.
    def enqueue_rehearsal!(rehearsal)
      job = enqueue_commit_job(rehearsal_source: rehearsal.source_path)
      rehearsal.refuse!(I18n.t('data_fix.commit.not_queued', error: 'enqueue refused')) unless job
    rescue StandardError => e
      rehearsal.refuse!(I18n.t('data_fix.commit.not_queued', error: "#{e.class}: #{e.message}"))
    end

    def redirect_to_summary(flash_messages)
      flash_messages.each { |key, message| flash[key] = message }
      redirect_to(data_fix_commit_summary_path(file_path: @file_path, anchor: 'commit-summary-rehearsal'))
    end

    # Report to update on an archive retry: the given id, else the last report of the source.
    def retry_report_for(source_path)
      Ops.safely do
        next unless Ops.available?

        Ops::CommitReport.find_by(id: params[:commit_report_id]) ||
          Ops::CommitReport.where(source_path:).recent.first ||
          Ops::CommitReport.create!(source_base: Ops::PipelineSource.base_for(source_path), source_path:,
                                    season_id: Ops::PipelineSource.season_id_for(source_path).nonzero?,
                                    status: 'committed_archive_failed', requested_by_user_id: current_user.id,
                                    requested_at: Time.current, sql_rel_path: params[:sql_filename].presence,
                                    sql_script_id: params[:script_id].presence&.to_i)
      end
    end

    # A retry is allowed only for a JSON source path under a results.new folder.
    def retryable_source?(source_path)
      source_path.end_with?('.json') && File.expand_path(source_path, Rails.root).include?("/#{Outbox::NEW_DIR}/")
    end
  end
end
