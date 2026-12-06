# frozen_string_literal: true

module Import
  module Committers
    #
    # = RelayBindingGuard
    #
    # Read-only checks of the bindings of the staged relays of a source (Import::Phase5Steps::RelayBinder), run by the
    # relay commit (Import::Committers::RelayResults) before the relays of a program are written. Refused:
    # - an existing relay bound by two staged relays of the source ('bound twice': both would overwrite it);
    # - an ambiguous binding: a staged relay left unbound while its program holds a relay of the same team that no
    #   staged relay of the source binds. The binder could not tell which staged relay is which existing one, so
    #   creating it would duplicate a relay: the Phase 5 verdict blocks on it ('ambiguous_relay_bindings') and the
    #   commit refuses it here; the operator binds the pair in Step 5 (or rebuilds Phase 5 once the data is fixed).
    # A staged relay of a team the program does not hold (or of a new team, or in a new program) is a plain create.
    #
    # The check of a program runs before any of its relays is written: the relays created by the commit itself are
    # never mistaken for unbound existing ones.
    #
    # @author Steve A.
    #
    class RelayBindingGuard
      # == Params:
      # - source_path: the source of the staged rows ('phase_file_path')
      def initialize(source_path:)
        @source_path = source_path
      end

      # The problems of the staged relays +staged_mrrs+ (DataImportMeetingRelayResult rows) committed into the
      # program +program_id+: [{ import_key:, details: }] (empty when none).
      def problems_for_program(program_id, staged_mrrs)
        rows = Array(staged_mrrs)
        bound_twice(rows) + ambiguous(program_id, rows)
      end

      # The problems of every relay of the source in an existing program (the staged program ids): for a check
      # before the commit writes anything.
      def problems
        staged = GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: @source_path).where.not(meeting_program_id: nil).to_a
        staged.group_by(&:meeting_program_id).flat_map { |program_id, rows| problems_for_program(program_id, rows) }
      end

      private

      # { mrr_id => [import keys] } of the staged relays of the source bound to an existing relay.
      def bound_keys
        @bound_keys ||= GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: @source_path).where.not(meeting_relay_result_id: nil)
                                                               .order(:import_key).pluck(:meeting_relay_result_id, :import_key)
                                                               .each_with_object({}) { |(id, key), index| (index[id] ||= []) << key }
      end

      def bound_twice(rows)
        rows.filter_map do |row|
          keys = bound_keys[row.meeting_relay_result_id.to_i]
          next unless keys && keys.size > 1 && keys.first == row.import_key

          { import_key: row.import_key, details: "existing relay #{row.meeting_relay_result_id} bound by #{keys.size} staged relays: #{keys.join(', ')}" }
        end
      end

      def ambiguous(program_id, rows)
        return [] unless program_id.to_i.positive?

        unbound = rows.select { |row| row.meeting_relay_result_id.to_i.zero? && row.team_id.to_i.positive? }
        return [] if unbound.empty?

        free = GogglesDb::MeetingRelayResult.unscoped.where(meeting_program_id: program_id, team_id: unbound.map(&:team_id).uniq)
                                            .order(:id).pluck(:id, :team_id).reject { |id, _team_id| bound_keys.key?(id) }
        unbound.filter_map do |row|
          ids = free.filter_map { |id, team_id| id if team_id == row.team_id }
          next if ids.empty?

          { import_key: row.import_key,
            details: "ambiguous relay binding: unbound relay of team #{row.team_id} while the existing relays #{ids.join(', ')} of the team in " \
                     "program #{program_id} are bound by no staged relay (bind them in Step 5)" }
        end
      end
    end
  end
end
