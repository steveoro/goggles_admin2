# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = IndividualBinder
    #
    # Phase 5 step binding the staged individual rows of one source to the existing results
    # (data_import_meeting_individual_results.meeting_individual_result_id):
    # - the exact pass (#find_existing_mir), asked by the populator while it stages each row;
    # - the second pass by swimmer (#bind_remaining_rows_by_swimmer!), run right after the individual rows are staged.
    #
    # One instance per Import::Phase5Populator (its existing-results index lives as long as the populator); it shares
    # the populator's stats hash (keys :mirs_matched, :binding_version, :cross_team_bindings, :ambiguous_bindings,
    # :ambiguous_bindings_count).
    #
    # @author Steve A.
    #
    class IndividualBinder
      # Version of the rules binding the staged individual rows to the existing results ('_meta.populate.binding_version',
      # also Import::Phase5Populator::BINDING_VERSION):
      # 2 = the exact (swimmer, team) pass plus the second pass by swimmer (#bind_remaining_rows_by_swimmer!).
      # A Phase 5 staged with an older version is stale (DataFix::Pipeline#stale?: 'staging_rules').
      BINDING_VERSION = 2
      # Ambiguous bindings kept in the stats (all of them are counted).
      AMBIGUOUS_BINDINGS_LIMIT = 50

      attr_reader :source_path, :stats

      # == Params:
      # - source_path: the source file of the staged rows (their 'phase_file_path')
      # - stats: the populator's stats hash
      def initialize(source_path:, stats:)
        @source_path = source_path
        @stats = stats
      end

      # Resets the binding stats (binding_version, cross_team_bindings, ambiguous_bindings, ambiguous_bindings_count).
      def reset_stats!
        @stats.merge!(binding_version: BINDING_VERSION, cross_team_bindings: 0, ambiguous_bindings: [], ambiguous_bindings_count: 0)
      end

      # Find existing MeetingIndividualResult for UPDATE operations (the exact pass)
      # Requires all 3 IDs to be present (meeting_program_id, swimmer_id, team_id): the first (lowest id) MIR of the
      # same swimmer and team in the program. A row left unbound here (a new team, a team changed by the import) may
      # still be bound by #bind_remaining_rows_by_swimmer!.
      def find_existing_mir(meeting_program_id, swimmer_id, team_id)
        return nil if meeting_program_id.nil? || swimmer_id.nil? || team_id.nil?

        Array(existing_mirs_for_program(meeting_program_id)[swimmer_id]).find { |mir_team_id, _id| mir_team_id == team_id }&.last
      end

      # Lazily preloads the existing MIRs of a program as
      # { swimmer_id => [[team_id, mir_id], ...] } (ordered by id): one query per program instead of one
      # per result. (Data imported by populate! never adds real MIR rows, so the
      # map stays coherent for the whole run.)
      def existing_mirs_for_program(meeting_program_id)
        @existing_mirs_for_program ||= {}
        @existing_mirs_for_program[meeting_program_id] ||= GogglesDb::MeetingIndividualResult
                                                           .where(meeting_program_id: meeting_program_id)
                                                           .order(:id)
                                                           .pluck(:swimmer_id, :team_id, :id)
                                                           .each_with_object({}) do |(swimmer_id, team_id, id), index|
                                                             (index[swimmer_id] ||= []) << [team_id, id]
                                                           end
      end

      # Second binding pass, run right after the individual rows are staged (inside the populate transaction).
      # Within one meeting a swimmer swims for one team, and the import decides which: a staged row left unbound by the
      # exact pass (its team is new, nil id, or differs from the team of the existing result) is bound to the existing
      # result of the same swimmer in the same program whatever its team, but only when the pairing is unique: exactly
      # one unbound row of this source and exactly one existing result not yet claimed by a row of this source.
      # Any other mix with candidates is recorded as an ambiguous binding (stats) and never bound: the Phase 5 verdict
      # blocks on it (DataFix::Verdicts::Phase5, 'ambiguous_mir_bindings'). The row keeps its own (import) team.
      #
      # == Params:
      # - ambiguous_limit: ambiguous bindings kept in stats[:ambiguous_bindings] (all of them are counted)
      def bind_remaining_rows_by_swimmer!(ambiguous_limit: AMBIGUOUS_BINDINGS_LIMIT) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        reset_stats!
        staged = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path)
        claimed = staged.where.not(meeting_individual_result_id: nil).distinct.pluck(:meeting_individual_result_id).to_set
        unbound = staged.where(meeting_individual_result_id: nil).where.not(swimmer_id: nil).where.not(meeting_program_id: nil)
                        .order(:id).to_a
        unbound.group_by(&:meeting_program_id).each do |meeting_program_id, program_rows|
          existing = existing_mirs_for_program(meeting_program_id)
          program_rows.group_by(&:swimmer_id).each do |swimmer_id, rows|
            mir_ids = Array(existing[swimmer_id]).map(&:last).uniq.reject { |mir_id| claimed.include?(mir_id) }
            next if mir_ids.empty?

            if rows.size == 1 && mir_ids.size == 1
              bind_row_across_teams!(rows.first, mir_ids.first)
              claimed << mir_ids.first
            else
              record_ambiguous_binding!(ambiguous_limit, meeting_program_id:, swimmer_id:, import_keys: rows.map(&:import_key), mir_ids:)
            end
          end
        end
      end

      private

      def bind_row_across_teams!(row, mir_id)
        row.update_columns(meeting_individual_result_id: mir_id) # rubocop:disable Rails/SkipsModelValidations
        @stats[:mirs_matched] += 1
        @stats[:cross_team_bindings] += 1
      end

      def record_ambiguous_binding!(limit, **entry)
        @stats[:ambiguous_bindings_count] += 1
        @stats[:ambiguous_bindings] << entry if @stats[:ambiguous_bindings].size < limit
      end
    end
  end
end
