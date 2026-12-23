# frozen_string_literal: true

module DataFix
  class CommitRehearsal
    #
    # = DataFix::CommitRehearsal::Checks
    #
    # The integrity checks of one meeting run by a commit rehearsal INSIDE its transaction, right before the rollback
    # (plain SELECTs, so they see what the commit wrote): [{ 'key', 'count', 'ids' (the first MAX_IDS) }], one entry
    # per check of CHECKS, in order:
    #
    # - 'duplicate_results': individual results of one swimmer twice in one program (ids: the programs);
    # - 'swimmer_in_two_programs': a swimmer in two programs of one event (ids: the events);
    # - 'relays_without_swimmers': relay results without any relay swimmer (ids: the relay results), a relay that did
    #   not start left out (Fix::StoredNoShows.timeless_no_show?: no time and an "NP" / "Assente" note), and so the
    #   ones the source gives without members (see the next one);
    # - 'relays_bare_in_source' (0.20.58, a notice, see NOTICES): the relays without swimmers among +bare_relay_ids+,
    #   the ones the source gives with a team and a time only: saved as they are, nothing to fix in the source;
    # - 'empty_programs': programs of the meeting without any result or entry (ids: the programs);
    # - 'ranked_out_of_race': disqualified, out-of-race or timeless results with a rank above 0 (ids: the individual
    #   results).
    # Same rules as the season checks Health::ResultChecks::*, kept as plain id lists here.
    #
    module Checks
      CHECKS = %w[duplicate_results swimmer_in_two_programs relays_without_swimmers relays_bare_in_source empty_programs
                  ranked_out_of_race].freeze
      # The checks that only inform: never a failed check, whatever they count.
      NOTICES = %w[relays_bare_in_source].freeze
      # The checks of a swimmer counted twice (the rehearsal card shouts "duplicates detected" when one fails).
      DUPLICATE_CHECKS = %w[duplicate_results swimmer_in_two_programs].freeze
      MAX_IDS = 20
      PROGRAMS = <<~SQL.squish
        JOIN meeting_events ON meeting_events.id = meeting_programs.meeting_event_id
        JOIN meeting_sessions ON meeting_sessions.id = meeting_events.meeting_session_id
      SQL

      module_function

      # Never raises (a check that fails to run is left out). +bare_relay_ids+: the relays the commit wrote from a
      # source relay without members (Import::Committers::RelayResults#bare_relay_ids).
      def call(meeting_id, bare_relay_ids: [])
        return [] unless meeting_id.to_i.positive?

        CHECKS.filter_map do |key|
          ids = key.start_with?('relays_') ? send(key, meeting_id.to_i, bare_relay_ids) : send(key, meeting_id.to_i)
          { 'key' => key, 'count' => ids.size, 'ids' => ids.first(MAX_IDS) }
        rescue StandardError => e
          Rails.logger.error("[DataFix::CommitRehearsal::Checks] #{key}: #{e.class}: #{e.message}")
          nil
        end
      end

      def individual_results(meeting_id)
        GogglesDb::MeetingIndividualResult.unscoped.joins(:meeting_program).joins(PROGRAMS).where(meeting_sessions: { meeting_id: })
      end

      def duplicate_results(meeting_id)
        individual_results(meeting_id).group('meeting_individual_results.meeting_program_id', 'meeting_individual_results.swimmer_id')
                                      .having('COUNT(*) > 1').pluck('meeting_individual_results.meeting_program_id').uniq
      end

      def swimmer_in_two_programs(meeting_id)
        individual_results(meeting_id).group('meeting_programs.meeting_event_id', 'meeting_individual_results.swimmer_id')
                                      .having('COUNT(DISTINCT meeting_individual_results.meeting_program_id) > 1')
                                      .pluck('meeting_programs.meeting_event_id').uniq
      end

      def relays_without_swimmers(meeting_id, bare_relay_ids = [])
        swimmerless_relays(meeting_id) - bare_relay_ids
      end

      def relays_bare_in_source(meeting_id, bare_relay_ids = [])
        swimmerless_relays(meeting_id) & bare_relay_ids
      end

      def swimmerless_relays(meeting_id)
        rows = GogglesDb::MeetingRelayResult.unscoped.joins(:meeting_program).joins(PROGRAMS).where(meeting_sessions: { meeting_id: })
                                            .pluck(*%w[id minutes seconds hundredths disqualification_notes].map { |name| "meeting_relay_results.#{name}" })
        ids = rows.reject { |_id, *timing_and_note| Fix::StoredNoShows.timeless_no_show?(*timing_and_note) }.map(&:first)
        ids - GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: ids).distinct.pluck(:meeting_relay_result_id)
      end

      def empty_programs(meeting_id)
        ids = GogglesDb::MeetingProgram.unscoped.joins(PROGRAMS).where(meeting_sessions: { meeting_id: }).pluck('meeting_programs.id')
        ids - GogglesDb::MeetingIndividualResult.unscoped.where(meeting_program_id: ids).distinct.pluck(:meeting_program_id) -
          GogglesDb::MeetingRelayResult.unscoped.where(meeting_program_id: ids).distinct.pluck(:meeting_program_id) -
          GogglesDb::MeetingEntry.unscoped.where(meeting_program_id: ids).distinct.pluck(:meeting_program_id)
      end

      def ranked_out_of_race(meeting_id)
        individual_results(meeting_id).where('meeting_individual_results.rank > 0')
                                      .where('meeting_individual_results.disqualified = TRUE OR meeting_individual_results.out_of_race = TRUE OR ' \
                                             '(meeting_individual_results.minutes * 6000 + meeting_individual_results.seconds * 100 + ' \
                                             'meeting_individual_results.hundredths) = 0')
                                      .pluck('meeting_individual_results.id')
      end
    end
  end
end
