# frozen_string_literal: true

module Import
  module Committers
    #
    # = RelayResults
    #
    # Mixin of Import::Committers::Main committing the relay results of a program (Phase 6): MeetingRelayResult,
    # its MeetingRelaySwimmers and their RelayLaps, from the data_import_* rows staged for the program, each row
    # hydrated (missing ids resolved, missing affiliations and badges created) and validated (preflight errors) first.
    #
    # Before the relays of a program are written, their bindings are checked (RelayBindingGuard: an existing relay
    # bound twice, or an unbound staged relay while the program holds an unbound relay of its team, are refused). A
    # leg of an existing relay is updated in place (MeetingRelaySwimmer: by its relay order), its relay laps realigned
    # to its swimmer. After the program, the counter caches of the relays and legs that got new children are
    # recomputed in the logged SQL (RelayCounters). #preflight_relay_bindings! runs the binding checks of the whole
    # source before any write (for Main#commit_all).
    #
    # Relay overwrite plan (re-import corrections, plan phase C3: RelayOverwrite, '_meta.relay_result_overwrite'):
    # #prepare_relay_overwrite! reads it before any write (and before the binding checks, which count a stored relay
    # leaving its program by a correction as bound); a staged relay with a planned correction updates its stored relay
    # in place (moved to the program of the staged relay, its legs matched by relay order); the deletions run before
    # the Phase 5 entities (#delete_relay_overwrite_candidates!), the merges after them (#merge_relay_overwrite_candidates!).
    #
    # A mixin, not a collaborator: it shares with Main the child committers, the id resolution helpers (which create
    # affiliations and badges through Main's committers and caches), the validation lookups preloaded for the whole
    # commit and the preflight error path, and the Main specs call these methods on the committer with its state set.
    # Needs from the including class: +source_path+, +stats+, +@sql_log+, +@logger+, +@season_id+, +phase1_data+,
    # +phase5_data+, +mrr_committer+, +mrs_committer+, +relay_lap_committer+, +resolve_team_id+, +resolve_swimmer_id+,
    # +resolve_badge_id_for_result+, +resolve_team_affiliation_id_for_result+, +team_affiliation_by_id+,
    # +badge_for_validation+ and +raise_phase5_binding_error!+.
    #
    # @author Steve A.
    #
    module RelayResults # rubocop:disable Metrics/ModuleLength
      # The ids of the relays committed from a staged relay without members: the source gives a team and a time only
      # (DataFix::CommitRehearsal::Checks tells them from the relays that lost their swimmers).
      def bare_relay_ids
        @bare_relay_ids ||= []
      end

      private

      # Commit relay results (MRR + MRS + RelayLaps) for a given program
      def commit_relay_results_for_program(program_key, program_id)
        # Retrieve MRRs bound to the program's key (import key order: a "#2" relay after its namesake)
        mrrs = GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path, meeting_program_key: program_key)
                                                      .includes(data_import_meeting_relay_swimmers: :data_import_relay_laps)
                                                      .order(:import_key).to_a
        refuse_relay_binding_problems!(relay_binding_guard.problems_for_program(program_id, mrrs))
        counters = Import::Committers::RelayCounters.new(sql_log: @sql_log)
        mrrs.each do |data_import_mrr|
          data_import_mrr.meeting_program_id ||= program_id
          hydrate_relay_result_links!(data_import_mrr)
          validate_relay_result_row!(data_import_mrr, expected_program_id: program_id)
          reassignment = apply_relay_reassignment!(data_import_mrr, program_id)

          # Pass resolved IDs explicitly to committer (for a correction: the stored relay, moved and updated in place)
          mrr_id = mrr_committer.commit(data_import_mrr, program_id: program_id, season_id: @season_id)
          relay_overwrite.record_reassigned!(mrr_id, reassignment) if reassignment
          relay_mrr_id_by_import_key[data_import_mrr.import_key] = mrr_id
          bare_relay_ids << mrr_id if data_import_mrr.data_import_meeting_relay_swimmers.empty?
          commit_relay_swimmers(data_import_mrr, mrr_id, counters)
        end
        counters.flush!
      end
      # -----------------------------------------------------------------------

      # The relay overwrite plan of the commit (RelayOverwrite; empty until #prepare_relay_overwrite!).
      def relay_overwrite
        @relay_overwrite ||= Import::Committers::RelayOverwrite.new(sql_log: @sql_log, stats:, logger: @logger)
      end

      # { staged import key => committed MRR id } of this commit (the merges look up the relay of a staged twin).
      def relay_mrr_id_by_import_key
        @relay_mrr_id_by_import_key ||= {}
      end

      # Reads the relay overwrite plan before any write (fails closed, see RelayOverwrite#prepare!).
      def prepare_relay_overwrite!
        meeting_id = phase1_data&.dig('data', 'id') || phase1_data&.dig('data', 'meeting_id')
        relay_overwrite.prepare!(phase5_data:, meeting_id:, source_path:)
      end

      def delete_relay_overwrite_candidates!
        relay_overwrite.delete_candidates!
      end

      def merge_relay_overwrite_candidates!
        relay_overwrite.merge_candidates!(mrr_id_by_import_key: relay_mrr_id_by_import_key)
      end

      # The planned correction of +data_import_mrr+, checked and applied (the staged row binds the stored relay it
      # corrects); nil without one.
      def apply_relay_reassignment!(data_import_mrr, program_id)
        reassignment = relay_overwrite.reassignment_for(data_import_mrr.import_key)
        return nil unless reassignment

        details = relay_overwrite.reassignment_error(reassignment, data_import_mrr, program_id)
        raise_phase5_binding_error!(entity_type: 'MeetingRelayResult', import_key: data_import_mrr.import_key, details:) if details
        data_import_mrr.meeting_relay_result_id = reassignment['source_mrr_id'].to_i
        reassignment
      end

      # The binding checks of every relay of the source (RelayBindingGuard#problems), before the commit writes anything
      # (raises the preflight error of the first problem; Phase 5 verdicts block on the same cases).
      def preflight_relay_bindings!
        refuse_relay_binding_problems!(relay_binding_guard.problems)
      end
      # -----------------------------------------------------------------------

      def relay_binding_guard
        @relay_binding_guard ||= Import::Committers::RelayBindingGuard.new(source_path:, reassigned: relay_overwrite.reassigned_ids)
      end

      def refuse_relay_binding_problems!(problems)
        problem = problems.first
        return unless problem

        details = problems.size > 1 ? "#{problem[:details]} (and #{problems.size - 1} more)" : problem[:details]
        raise_phase5_binding_error!(entity_type: 'MeetingRelayResult', import_key: problem[:import_key], details:)
      end
      # -----------------------------------------------------------------------

      # Commits the relay swimmers of a committed relay and their laps; the relays and legs getting new children are
      # touched in +counters+.
      def commit_relay_swimmers(data_import_mrr, mrr_id, counters)
        data_import_mrr.data_import_meeting_relay_swimmers.each do |data_import_mrs|
          if data_import_mrs.meeting_relay_result_id.to_i.positive? && data_import_mrs.meeting_relay_result_id.to_i != mrr_id
            raise_phase5_binding_error!(
              entity_type: 'MeetingRelaySwimmer',
              import_key: data_import_mrs.import_key,
              details: "meeting_relay_result_id=#{data_import_mrs.meeting_relay_result_id} mismatches parent mrr_id=#{mrr_id}"
            )
          end
          data_import_mrs.meeting_relay_result_id = mrr_id
          hydrate_relay_swimmer_links!(data_import_mrs, parent_mrr: data_import_mrr)
          validate_relay_swimmer_row!(data_import_mrs, parent_mrr: data_import_mrr)

          # Fail fast if commit fails:
          created_before = stats[:mrss_created]
          mrs_id = mrs_committer.commit(data_import_mrs, team_id: data_import_mrr.team_id)
          counters.touch_relay!(mrr_id) if stats[:mrss_created] > created_before
          commit_relay_laps(data_import_mrs, mrs_id:, mrr_id:, team_id: data_import_mrr.team_id, counters:)
        end
      end
      # -----------------------------------------------------------------------

      def commit_relay_laps(data_import_mrs, mrs_id:, mrr_id:, team_id:, counters:)
        data_import_mrs.data_import_relay_laps.each do |data_import_relay_lap|
          created_before = stats[:relay_laps_created]
          relay_lap_committer.commit(
            data_import_relay_lap,
            mrs_id: mrs_id,
            mrr_id: mrr_id,
            swimmer_id: data_import_mrs.swimmer_id,
            team_id: team_id,
            mrs_length: data_import_mrs.length_in_meters
          )
          counters.touch_leg!(mrs_id) if stats[:relay_laps_created] > created_before
        end
      end
      # -----------------------------------------------------------------------

      def validate_relay_result_row!(data_import_mrr, expected_program_id:)
        if data_import_mrr.meeting_program_id.to_i.positive? && data_import_mrr.meeting_program_id.to_i != expected_program_id.to_i
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelayResult',
            import_key: data_import_mrr.import_key,
            details: "meeting_program_id=#{data_import_mrr.meeting_program_id} mismatches expected program_id=#{expected_program_id}"
          )
        end

        effective_program_id = data_import_mrr.meeting_program_id.to_i.positive? ? data_import_mrr.meeting_program_id.to_i : expected_program_id.to_i
        missing = []
        missing << 'meeting_program_id' unless effective_program_id.positive?
        missing << 'team_id' unless data_import_mrr.team_id.to_i.positive?

        if missing.any?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelayResult',
            import_key: data_import_mrr.import_key,
            details: "missing required FK(s): #{missing.join(', ')}"
          )
        end

        unless data_import_mrr.team_affiliation_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelayResult',
            import_key: data_import_mrr.import_key,
            details: "unresolvable team_affiliation for team_id=#{data_import_mrr.team_id}, season_id=#{@season_id}"
          )
        end

        affiliation = team_affiliation_by_id(data_import_mrr.team_affiliation_id)
        return if affiliation && affiliation.team_id == data_import_mrr.team_id && affiliation.season_id == @season_id

        raise_phase5_binding_error!(
          entity_type: 'MeetingRelayResult',
          import_key: data_import_mrr.import_key,
          details: "team_affiliation mismatch: team_affiliation_id=#{data_import_mrr.team_affiliation_id}, " \
                   "team_id=#{data_import_mrr.team_id}, season_id=#{@season_id}"
        )
      end
      # -----------------------------------------------------------------------

      def validate_relay_swimmer_row!(data_import_mrs, parent_mrr:)
        unless parent_mrr&.team_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelaySwimmer',
            import_key: data_import_mrs.import_key,
            details: "parent relay team is missing for parent_import_key=#{data_import_mrs.parent_import_key}"
          )
        end

        missing = []
        missing << 'swimmer_id' unless data_import_mrs.swimmer_id.to_i.positive?

        if missing.any?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelaySwimmer',
            import_key: data_import_mrs.import_key,
            details: "missing required FK(s): #{missing.join(', ')}"
          )
        end

        unless data_import_mrs.badge_id.to_i.positive?
          raise_phase5_binding_error!(
            entity_type: 'MeetingRelaySwimmer',
            import_key: data_import_mrs.import_key,
            details: "unresolvable badge for swimmer_id=#{data_import_mrs.swimmer_id}, parent_team_id=#{parent_mrr.team_id}, season_id=#{@season_id}"
          )
        end

        badge = badge_for_validation(data_import_mrs.badge_id)
        return if badge && badge.swimmer_id == data_import_mrs.swimmer_id && badge.team_id == parent_mrr.team_id

        raise_phase5_binding_error!(
          entity_type: 'MeetingRelaySwimmer',
          import_key: data_import_mrs.import_key,
          details: "badge/team/swimmer mismatch: badge_id=#{data_import_mrs.badge_id}, " \
                   "swimmer_id=#{data_import_mrs.swimmer_id}, parent_team_id=#{parent_mrr.team_id}"
        )
      end
      # -----------------------------------------------------------------------

      def hydrate_relay_result_links!(data_import_mrr)
        data_import_mrr.team_id ||= resolve_team_id(data_import_mrr.team_id, data_import_mrr.team_key)

        return if data_import_mrr.team_affiliation_id.to_i.positive?

        resolved_ta_id = resolve_team_affiliation_id_for_result(
          team_id: data_import_mrr.team_id,
          team_key: data_import_mrr.team_key,
          create_missing: true
        )
        data_import_mrr.team_affiliation_id = resolved_ta_id if resolved_ta_id.to_i.positive?
      end
      # -----------------------------------------------------------------------

      def hydrate_relay_swimmer_links!(data_import_mrs, parent_mrr:)
        data_import_mrs.swimmer_id ||= resolve_swimmer_id(data_import_mrs.swimmer_id, data_import_mrs.swimmer_key)
        parent_mrr.team_id ||= resolve_team_id(parent_mrr.team_id, parent_mrr.team_key)

        return if data_import_mrs.badge_id.to_i.positive?

        resolved_badge_id = resolve_badge_id_for_result(
          swimmer_id: data_import_mrs.swimmer_id,
          swimmer_key: data_import_mrs.swimmer_key,
          team_id: parent_mrr.team_id,
          team_key: parent_mrr.team_key,
          create_missing: true
        )
        data_import_mrs.badge_id = resolved_badge_id if resolved_badge_id.to_i.positive?
      end
      # -----------------------------------------------------------------------
    end
  end
end
