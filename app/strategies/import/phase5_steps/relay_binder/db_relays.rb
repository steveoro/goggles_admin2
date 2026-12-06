# frozen_string_literal: true

require 'set'

module Import
  module Phase5Steps
    class RelayBinder
      #
      # = RelayBinder::DbRelays
      #
      # The existing relays of the programs a RelayBinder looks at, loaded once per program (two queries per load:
      # the relays, their swimmer sets) and kept for the whole build (Phase 5 never writes MeetingRelayResults).
      #
      class DbRelays
        # A DB relay (MeetingRelayResult): +hundredths+ is its time; its swimmer set is empty when it has no swimmers.
        Row = Data.define(:id, :meeting_program_id, :team_id, :hundredths, :swimmer_set) do
          def swimmers? = swimmer_set.any?
          def timing = Timing.new(hundredths:).to_s
        end

        def initialize
          @by_program = {}
        end

        # The relays (Row) of +program_id+, by id.
        def of_program(program_id)
          load!([program_id]) unless @by_program.key?(program_id.to_i)
          @by_program[program_id.to_i]
        end

        # The relays (Row) of every program of the event +meeting_event_id+, by program and id.
        def of_event(meeting_event_id)
          program_ids = GogglesDb::MeetingProgram.unscoped.where(meeting_event_id:).order(:id).pluck(:id)
          load!(program_ids)
          program_ids.flat_map { |program_id| @by_program[program_id] }
        end

        private

        # Loads the relays of +program_ids+ not loaded yet, with their swimmer sets.
        def load!(program_ids)
          missing = program_ids.map(&:to_i).uniq - @by_program.keys
          return if missing.empty?

          missing.each { |program_id| @by_program[program_id] = [] }
          rows = GogglesDb::MeetingRelayResult.unscoped.where(meeting_program_id: missing).order(:id)
                                              .pluck(:id, :meeting_program_id, :team_id, :minutes, :seconds, :hundredths)
          swimmers = swimmer_sets(rows.map(&:first))
          rows.each do |id, program_id, team_id, *timing|
            @by_program[program_id] << Row.new(id:, meeting_program_id: program_id, team_id:, hundredths: hundredths_of(*timing),
                                               swimmer_set: swimmers[id] || Set.new)
          end
        end

        def hundredths_of(minutes, seconds, hundredths)
          (minutes.to_i * 6000) + (seconds.to_i * 100) + hundredths.to_i
        end

        def swimmer_sets(mrr_ids)
          return {} if mrr_ids.empty?

          GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: mrr_ids).pluck(:meeting_relay_result_id, :swimmer_id)
                                        .each_with_object({}) { |(mrr_id, swimmer_id), sets| (sets[mrr_id] ||= Set.new) << swimmer_id }
        end
      end
    end
  end
end
