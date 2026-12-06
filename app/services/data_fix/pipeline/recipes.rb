# frozen_string_literal: true

module DataFix
  class Pipeline
    #
    # = DataFix::Pipeline::Recipes
    #
    # The five phase builds, moved as they were from the review actions of the Data-Fix controllers
    # (the solvers write the phase file; Phase 5 also stages the results in the data_import_* tables).
    # Each recipe returns a Hash: { notice: optional flash text, stats: optional Hash }.
    #
    # Phase 5 no longer runs Import::Solvers::ResultSolver: Import::Phase5Populator always rewrote its output.
    #
    module Recipes
      module_function

      def build(pipeline, phase)
        send(:"build_phase#{Integer(phase)}", pipeline)
      end

      # Keyword passed to the solvers / populator: always the pipeline's own sink, so that one operation covers the
      # whole build (an interactive request: its Import::Progress::Cable, one +op+ of the progress strip; a job: its
      # Null / Ops sink).
      def progress_option(pipeline)
        { progress: pipeline.progress }
      end

      def build_phase1(pipeline)
        Import::Solvers::Phase1Solver.new(season: pipeline.season)
                                     .build!(source_path: pipeline.source_path, lt_format: pipeline.lt_format)
        {}
      end

      def build_phase2(pipeline)
        Import::Solvers::TeamSolver.new(season: pipeline.season, **progress_option(pipeline))
                                   .build!(source_path: pipeline.source_path, lt_format: pipeline.lt_format)
        {}
      end

      def build_phase3(pipeline)
        Import::Solvers::SwimmerSolver.new(season: pipeline.season, categories_cache: pipeline.categories_cache,
                                           **progress_option(pipeline))
                                      .build!(source_path: pipeline.source_path, lt_format: pipeline.lt_format,
                                              phase1_path: pipeline.phase_path(1), phase2_path: pipeline.phase_path(2))
        {}
      end

      def build_phase4(pipeline)
        Import::Solvers::EventSolver.new(season: pipeline.season)
                                    .build!(source_path: pipeline.source_path, lt_format: pipeline.lt_format,
                                            phase1_path: pipeline.phase_path(1))
        {}
      end

      # Stages the results (data_import_* tables) and writes the Phase 5 program list; then verifies the staged
      # rows that have exactly one perfect match in the DB (DataFix::ResultVerifier); then refreshes the
      # individual-result and the relay-result overwrite blocks from the final staged rows
      # (DataFix::OverwriteMetadata.refresh_phase5!, '_meta.individual_result_overwrite' and '_meta.relay_result_overwrite':
      # switches and operator choices kept; a result-free source is left alone), so that an unattended build carries
      # the corrections the commit applies; last, once every binding pass is done, checks the ranks of every staged
      # program against the times (Import::Phase5Steps::ProgramRanks: recomputed, or kept and listed as unverified
      # when the DB program holds valid results the source lacks; '_meta.ranks', stats :ranks_*).
      # Runs inside the build lease, before the build stamp ('_meta' only: no edit).
      def build_phase5(pipeline)
        populator = Import::Phase5Populator.new(
          source_path: pipeline.source_path,
          phase1_path: pipeline.phase_path(1), phase2_path: pipeline.phase_path(2),
          phase3_path: pipeline.phase_path(3), phase4_path: pipeline.phase_path(4),
          **progress_option(pipeline)
        )
        pipeline.progress.call('Populating phase 5...', 0, 100)
        stats = populator.populate!
        verify = DataFix::ResultVerifier.new(source_path: pipeline.source_path, season_id: pipeline.season&.id)
                                        .verify_all!(progress: pipeline.progress)
        DataFix::OverwriteMetadata.refresh_phase5!(pipeline)
        DataFix::OverwriteMetadata.refresh_phase5!(pipeline, key: DataFix::OverwriteMetadata::RELAY_META_KEY)
        ranks = rank_programs(pipeline)
        {
          notice: "Phase 5 rebuilt. Populated DB: #{stats[:mir_created]} results, #{stats[:laps_created]} laps",
          stats: stats.merge(auto_verify: verify).merge(ranks)
        }
      end

      # The rank step of the Phase 5 build (after the binding passes): the staging was just rebuilt, so the printed
      # ranks stored by an earlier run are ignored. Returns its stats.
      def rank_programs(pipeline)
        pipeline.progress.call('Checking the ranks...', 99, 100)
        Import::Phase5Steps::ProgramRanks.refresh!(pipeline, fresh: true)
      end
    end
  end
end
