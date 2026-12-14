# frozen_string_literal: true

module Sources
  module Archive
    #
    # = Sources::Archive::Report
    #
    # What an Archive / Move back (Sources::Archive::Run) leaves behind besides the moves: one ops event and a fresh
    # Season board.
    #
    module Report
      EVENT_KINDS = { archive: 'sources.file_archived', move_back: 'sources.file_moved_back' }.freeze

      module_function

      # Records the event of a run (never raises: Ops.record_event!). +outcomes+: Sources::Cleanup::Mover::Outcome list.
      def record!(direction:, season_id:, main:, outcomes:, error:, run_dir:, destination:, guard:) # rubocop:disable Metrics/ParameterLists
        done = outcomes.select(&:done?)
        Ops.record_event!(
          kind: EVENT_KINDS.fetch(direction), level: error ? 'error' : 'success', actor: 'operator', season_id:,
          subject_type: 'source_file', subject_key: main,
          data: {
            'moves' => done.map { |outcome| [guard.relative(outcome.from), guard.relative(outcome.to)] },
            'duplicates' => done.count(&:duplicate?), 'run_dir' => run_dir, 'error' => error
          },
          link_path: Rails.application.routes.url_helpers.sources_files_path(dir: destination)
        )
      end

      # Drops the board snapshot of the season and pings the open boards (logged, never raises).
      def refresh_board!(season_id)
        SeasonBoard::Snapshot.invalidate!(season_id)
        SeasonBoard::Notifier.ping
      rescue StandardError => e
        Rails.logger.warn("[Sources::Archive] board refresh failed: #{e.class}: #{e.message}")
      end
    end
  end
end
