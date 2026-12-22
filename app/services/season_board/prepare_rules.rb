# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PrepareRules
  #
  # (0.20.53) The per-source rules of the board planner (SeasonBoard::PipelinePlanner), shared with the catch-up of a
  # year pair (SeasonBoard::CatchUp): which prepare a source in review needs, whether its last run is too recent to
  # queue another one, whether a rebuild would build nothing, whether its phase files hold operator edits. All read a
  # source's PipelineIndex::Facts; none queues anything.
  #
  module PrepareRules
    module_function

    # A finished prepare run is not followed by another one for the same source before this.
    REQUEUE_AFTER = 10.minutes
    # ... nor a refused one before this.
    REFUSED_REQUEUE_AFTER = 1.hour

    # A prepare request for a source.
    Request = Data.define(:mode, :up_to, :phases)

    # The prepare a source in review needs (nil: none): new entities to match again after a commit, stale or outdated
    # phases, or a Phase 5 whose collision cleared.
    def review_request(facts)
      return nil unless facts
      return Request.new(mode: 'refresh_new_entities', up_to: 5, phases: nil) if facts.db_behind?
      return Request.new(mode: 'rebuild_stale', up_to: 5, phases: nil) if facts.stale_phases.any? || !facts.fresh?
      return Request.new(mode: 'rebuild_stale', up_to: 5, phases: [5]) if collision_cleared?(facts)

      nil
    end

    # Phase 5 is blocked by import_key collisions whose other sources were committed after the verdict.
    def collision_cleared?(facts)
      bases = Array(facts.collision_bases)
      return false if bases.empty?

      Ops.safely(false) do
        verdict = Ops::PhaseVerdict.find_by(pipeline_source_id: facts.source_id, phase: 5)
        next false unless verdict&.checked_at

        Ops::CommitReport.where(source_base: bases, status: Ops::CommitReport::COMMITTED_STATUSES)
                         .exists?(['finished_at > ?', verdict.checked_at])
      end
    end

    # A prepare run of the source ended (or was queued) less than REQUEUE_AFTER ago (REFUSED_REQUEUE_AFTER when
    # refused): the next pass decides (no loop on the same source).
    def recently_run?(facts, now: Time.current)
      run = facts&.last_run
      return false unless run

      at = run.finished_at || run.updated_at || run.created_at
      window = run.status == 'refused' ? REFUSED_REQUEUE_AFTER : REQUEUE_AFTER
      at.present? && at > now - window
    end

    # A plain rebuild_stale (all phases, no stale verdict: only outdated ones) of a source whose last prepare run ended
    # 'done' after its newest file: nothing changed since that run, so the same prepare would build nothing again.
    # Never for verdicts of an older checker version (PipelineIndex::Facts#verdict_version_behind?, 0.10.111): the
    # prepare recomputes them (and rebuilds the phases they now find stale) with the current version, once.
    def no_op_rebuild?(request, facts)
      return false unless plain_rebuild?(request, facts) && !facts.verdict_version_behind?

      run = facts.last_run
      return false unless run&.status == 'done' && run.finished_at.present?

      facts.newest_file_at.nil? || run.finished_at >= facts.newest_file_at
    end

    # A rebuild_stale of all the phases asked only by outdated verdicts (no stale verdict stored).
    def plain_rebuild?(request, facts)
      request.mode == 'rebuild_stale' && request.phases.nil? && facts.stale_phases.empty?
    end

    # True when the phase files of the source of +entry+ (a DiskIndex::Entry) hold operator edits (adopted pre-existing
    # files included). Read from the files themselves (the ops mirror can lag); an unreadable source counts as edited.
    # The pipeline is built on the working copy (PipelineIndex.working_copy: never the LT2 stored by a prepare that never
    # started, whose '<base>-phaseN.json' names would miss the '<base>-lt4-phaseN.json' files and read as edited).
    def edited?(entry, facts)
      return true if facts&.edited_recorded?

      source = PipelineIndex.active_source(entry)
      return false if source.nil? || source.phase_paths.blank?

      files_edited?(source, PipelineIndex.working_copy(facts&.source_path, source) || source.review_path)
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PrepareRules] edit check failed for #{facts&.base || entry.inspect.truncate(80)}: #{e.class}: #{e.message}")
      true
    end

    # True when the phase files at +path+ hold edits, or are not the ones the board found (named differently).
    def files_edited?(source, path)
      data_fix = DataFix::Pipeline.for(path, progress: Import::Progress::Null.new, actor: :auto)
      return true unless source.phase_paths.values.map(&:to_s).sort == present_phase_paths(data_fix)

      data_fix.any_edited?
    end

    def present_phase_paths(data_fix)
      DataFix::Pipeline::PHASES.map { |phase| data_fix.phase_path(phase).to_s }.select { |path| File.exist?(path) }.sort
    end
  end
end
