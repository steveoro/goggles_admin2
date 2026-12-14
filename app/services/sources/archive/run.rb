# frozen_string_literal: true

module Sources
  module Archive
    #
    # = Sources::Archive::Run
    #
    # One Archive (working season folder => its '.done' sibling) or Move back ('.done' => working folder) of the file
    # at +relative+ and of the files that move with it (Sources::Archive::Group), as the Files tab buttons ask.
    #
    # Everything is checked again at click time, and nothing moves on any refusal:
    # - the ops DB must be readable (:ops_unavailable), no clean-up apply may hold the season (:apply_running, the
    #   Sources::Cleanup::ApplyLock the clean-up uses: this run holds it too);
    # - the file must still be there (:missing, FileGuard reasons), not be a symlink (:symlink) and have a group
    #   (:not_archivable); a results set moves back only when the Archive button put it in 'results.done'
    #   (:committed_set, Sources::Archive::Journal);
    # - nothing may work on it right now (Sources::Cleanup::Safety#busy_base_refusal, #fin_refusal, #busy_file_refusal,
    #   #pdf_scan_refusal): a set in review or with edits is the operator's call and moves;
    # - names: on an Archive a different file under a taken name refuses the whole group (:name_collision; an identical
    #   copy goes to the duplicates folder of the run), on a Move back any taken name does.
    #
    # The moves use the clean-up's no-clobber move (Sources::Cleanup::Mover, hard link + unlink) and its run folder
    # ('results.backup/<season>/archive-<UTC time>/' or 'moveback-...', with MOVES.txt), main file first. An Archive of
    # a results set purges its staged data_import_* rows (as a commit does); the Ops::PipelineSource row is left as it
    # is (the board drops a source that is no longer in 'results.new'). The board snapshot is invalidated and pinged,
    # and one event is recorded ('sources.file_archived' / 'sources.file_moved_back').
    #
    class Run
      DIRECTIONS = %i[archive move_back].freeze
      PREFIXES = { archive: 'archive-', move_back: 'moveback-' }.freeze

      Result = Data.define(:status, :reason, :group, :outcomes, :run_dir, :error, :destination) do
        def done? = status == :done
        def refused? = status == :refused
      end

      attr_reader :relative, :direction, :season_id

      def initialize(relative:, direction:, data_root: Sources.data_root, now: Time.current, safety_options: {})
        raise ArgumentError, "unknown direction: #{direction.inspect}" unless DIRECTIONS.include?(direction)

        @relative = relative.to_s
        @direction = direction
        @data_root = Pathname.new(data_root)
        @now = now
        @safety_options = safety_options
        @season_id = Archive.season_of(@relative)
      end

      def call
        return refused(:ops_unavailable) unless Ops.safely(false) { Ops.available? }

        reason = path_reason
        return refused(reason) if reason

        result = nil
        locked = Cleanup::ApplyLock.new(season_id).synchronize { result = checked_run }
        locked ? result : refused(:apply_running)
      end

      private

      def guard = @guard ||= FileGuard.new(root: @data_root)

      # Refusal on the path alone (before the lock): outside / missing / blank, a symlink, no paired season folder.
      def path_reason
        return :symlink if @data_root.join(@relative).cleanpath.symlink?

        @relative = guard.relative(guard.resolve!(@relative))
        @season_id = Archive.season_of(@relative)
        :not_archivable unless destination
      rescue FileGuard::Refused => e
        e.reason
      end

      def destination
        direction == :archive ? Archive.done_folder_for(@relative) : Archive.working_folder_for(@relative)
      end

      def checked_run
        @group = Group.for(@relative, data_root: @data_root)
        return refused(:not_archivable) unless @group
        return refused(:committed_set) if committed_set?

        reason = busy_reason || collision_reason
        reason ? refused(reason) : move_group
      end

      def committed_set?
        direction == :move_back && @group.kind == :results_set &&
          !Journal.new(data_root: @data_root, season_id:).set_movable_back?(@group.files, base: @group.base)
      end

      def busy_reason
        safety = Cleanup::Safety.new(season_id:, data_root: @data_root, now: @now, holds_apply_lock: true, **@safety_options)
        base_reason(safety) ||
          @group.files.lazy.filter_map { |file| safety.busy_file_refusal(absolute(file)) }.first ||
          (safety.pdf_scan_refusal(absolute(@group.main)) if @group.kind == :result_pdf)
      end

      def base_reason(safety)
        return unless @group.base

        safety.busy_base_refusal(@group.base) ||
          safety.fin_refusal(SeasonBoard::DiskIndex.new(season_id:, data_dir: @data_root).fin_event_id_for_base(@group.base))
      end

      # :name_collision when a file of the group would land on a taken name (an identical copy is fine on an Archive).
      def collision_reason
        target = @data_root.join(destination)
        collisions = @group.files.map { |file| mover.collision(absolute(file), target) }
        :name_collision if collisions.any? { |kind| kind == :different || (kind && direction == :move_back) }
      end

      def move_group
        outcomes = []
        error = nil
        @group.files.each do |file|
          outcome = move(file)
          outcomes << outcome
          next if outcome.done?

          error = "#{file}: #{outcome.reason}"
          break
        rescue StandardError => e
          error = "#{file}: #{e.class}: #{e.message}".truncate(300)
          break
        end
        finish(outcomes, error)
      end

      def move(file)
        options = direction == :archive ? { duplicate_origin: @relative.split('/').first } : {}
        mover.call(absolute(file), dir: @data_root.join(destination), **options)
      end

      def mover
        @mover ||= begin
          run_folder = Cleanup::RunFolder.new(root: guard.root, season_id:, now: @now, prefix: PREFIXES.fetch(direction))
          if direction == :archive
            Cleanup::Mover.new(guard:, run_folder:, allowed_protected: Cleanup::PROTECTED_NAMES.keys)
          else
            Cleanup::Mover.new(guard:, run_folder:, from_done: true)
          end
        end
      end

      def finish(outcomes, error)
        Rails.logger.error("[Sources::Archive::Run] #{direction} #{@relative}: stopped at #{error}") if error
        purge_staging(outcomes)
        Report.refresh_board!(season_id)
        run_dir = @mover.run_folder.relative
        Report.record!(direction:, season_id:, main: @group.main, outcomes:, error:, run_dir:, destination:, guard:)
        Result.new(status: error ? :failed : :done, reason: nil, group: @group, outcomes:, run_dir:, error:, destination:)
      end

      # An Archive of a results set drops its staged rows (keyed by the source path they were staged from).
      def purge_staging(outcomes)
        return unless direction == :archive && @group.kind == :results_set

        outcomes.select(&:done?).map(&:from).select { |from| Group.source_name?(File.basename(from)) }.each do |from|
          DataFix::CommitArchiver.purge_staging_rows(from.to_s)
        end
      end

      def absolute(file) = @data_root.join(file)

      def refused(reason)
        Result.new(status: :refused, reason:, group: @group, outcomes: [], run_dir: nil, error: nil, destination:)
      end
    end
  end
end
