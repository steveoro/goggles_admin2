# frozen_string_literal: true

module Import
  module Committers
    #
    # = IndividualOverwrite
    #
    # Phase 6 collaborator of Import::Committers::Main applying the changes of EXISTING individual results that go
    # beyond the plain update of a bound row:
    # - the overwrite plan of Phase 5 (DataFix::IndividualResultOverwriteReconciler.commit_plan_for): deletions
    #   (#delete_candidates!), merges into the imported targets (#merge_candidates!) and corrections in place
    #   (#reassignment_error before the update, #reconcile_reassigned_laps! after it);
    # - the team realignments: the laps of a result whose team changed (#realign_laps_to_result!) and the results of
    #   this meeting left on the old team of a badge moved by Phase 3 (#sweep_moved_badge_results!).
    #
    # It writes to the committer's SQL log, stats and logger (the same objects, so the log order is the call order);
    # the plan data is passed by the caller on every call.
    #
    # @author Steve A.
    #
    class IndividualOverwrite # rubocop:disable Metrics/ClassLength
      attr_reader :sql_log, :stats, :logger, :source_path

      # == Params:
      # - sql_log: the committer's SQL log (Array of statements)
      # - stats: the committer's stats hash
      # - logger: the committer's Import::PhaseCommitLogger
      # - source_path: the source file of the staged rows (their 'phase_file_path')
      def initialize(sql_log:, stats:, logger:, source_path:)
        @sql_log = sql_log
        @stats = stats
        @logger = logger
        @source_path = source_path
      end

      # Deletes the results selected for deletion (with their laps), laps first.
      #
      # == Params:
      # - ids: the MeetingIndividualResult ids of the plan's 'delete_ids'
      def delete_candidates!(ids)
        return if ids.blank?

        lap_scope = GogglesDb::Lap.where(meeting_individual_result_id: ids)
        lap_count = lap_scope.count
        lap_scope.delete_all
        mir_count = GogglesDb::MeetingIndividualResult.where(id: ids).delete_all

        @stats[:laps_deleted] += lap_count
        @stats[:mirs_deleted] += mir_count
        where_clause = ids.size == 1 ? "= #{ids.first}" : "IN (#{ids.join(', ')})"
        @sql_log << "DELETE FROM laps WHERE meeting_individual_result_id #{where_clause};" if lap_count.positive?
        @sql_log << "DELETE FROM meeting_individual_results WHERE id #{where_clause};" if mir_count.positive?
        ids.each do |id|
          @logger.log_success(entity_type: 'MIR', entity_id: id, action: 'deleted')
        end
      end

      # Merge selected overwrite candidates into their matching imported targets.
      # This runs after Main#commit_phase5_entities so target MIRs and programs exist.
      #
      # == Params:
      # - merge_targets: the plan's 'merge_targets' ({ source MIR id => target snapshot })
      # - mir_id_by_import_key: { staged import key => committed MIR id } of this commit
      # - program_id_by_key: { program key => committed MeetingProgram id } of this commit
      def merge_candidates!(merge_targets, mir_id_by_import_key:, program_id_by_key:)
        return if merge_targets.blank?

        merge_targets.each do |source_id, target|
          source_mir = GogglesDb::MeetingIndividualResult.find_by(id: source_id)
          unless source_mir
            Rails.logger.warn("[Main] Merge source MIR #{source_id} not found, skipping")
            next
          end

          target_mir = resolve_target_mir(target, mir_id_by_import_key:, program_id_by_key:)
          unless target_mir
            Rails.logger.warn("[Main] Merge target for source MIR #{source_id} not found, falling back to deletion")
            delete_source_mir_and_laps!(source_mir)
            next
          end

          replace_target_laps_for_timing_change!(target, target_mir)
          moved_lap_ids = target['timing_exact'] == false ? [] : move_laps_to_target(source_mir, target_mir)
          delete_remaining_source_laps!(source_mir, moved_lap_ids)
          delete_source_mir!(source_mir, merged: true)
        end
      end

      # Checks a planned correction in place (reassignment) against the staged row it is applied to: the details of
      # the first failed check, nil when the reassignment is valid (the caller raises its preflight error).
      # A reassignment (correction in place) keeps the swimmer; it changes the team only when the reconciler planned
      # it ('team_change') from the team the source result still has, for the team key of the staged row.
      def reassignment_error(reassignment, data_import_mir, program_id)
        source_id = reassignment['source_mir_id'].to_i
        source_mir = GogglesDb::MeetingIndividualResult.find_by(id: source_id)
        return "reassign source MIR #{source_id} not found" unless source_mir
        return "reassign source MIR #{source_id} swimmer mismatch" if source_mir.swimmer_id.to_i != data_import_mir.swimmer_id.to_i

        if source_mir.team_id.to_i != data_import_mir.team_id.to_i && !planned_team_change?(reassignment, source_mir, data_import_mir)
          return "reassign source MIR #{source_id} team mismatch (team #{source_mir.team_id} -> " \
                 "#{data_import_mir.team_id.inspect}, not a planned team change)"
        end
        return "reassign source MIR #{source_id} already belongs to target program #{program_id}" if source_mir.meeting_program_id.to_i == program_id.to_i
        return 'staged target timing changed after reconciliation planning' if reassignment['timing'].to_s != data_import_mir.to_timing.to_s

        conflict = GogglesDb::MeetingIndividualResult.where(meeting_program_id: program_id, swimmer_id: data_import_mir.swimmer_id)
                                                     .where.not(id: source_id).exists?
        return unless conflict

        "correct-program MIR already exists for program #{program_id}"
      end

      # After the correction in place of +mir_id+: the old laps of lengths the source doesn't list are deleted when
      # the timing changed, and the surviving laps realigned to the corrected program, swimmer and team.
      def reconcile_reassigned_laps!(mir_id, reassignment, imported_laps)
        lap_scope = GogglesDb::Lap.where(meeting_individual_result_id: mir_id)
        unless reassignment['timing_exact'] == true
          imported_lengths = imported_laps.filter_map(&:length_in_meters).uniq
          stale_scope = lap_scope
          stale_scope = stale_scope.where.not(length_in_meters: imported_lengths) if imported_lengths.any?
          stale_ids = stale_scope.pluck(:id)
          if stale_ids.any?
            stale_scope.delete_all
            stats[:laps_deleted] += stale_ids.size
            where_clause = stale_ids.size == 1 ? "id = #{stale_ids.first}" : "id IN (#{stale_ids.join(', ')})"
            sql_log << "DELETE FROM laps WHERE #{where_clause};"
          end
        end

        mir = GogglesDb::MeetingIndividualResult.find(mir_id)
        stats[:mirs_reassigned] += 1
        surviving_scope = GogglesDb::Lap.where(meeting_individual_result_id: mir_id)
        lap_ids = surviving_scope.pluck(:id)
        if lap_ids.empty?
          logger.log_success(entity_type: 'MIR', entity_id: mir_id, action: 'reassigned to corrected program')
          return
        end

        update_sql = bulk_lap_realign_sql(mir)
        sql_log << update_sql
        GogglesDb::Lap.connection.update(update_sql)
        stats[:laps_reassigned] += lap_ids.size
        logger.log_success(entity_type: 'MIR', entity_id: mir_id, action: 'reassigned to corrected program')
      end

      # Realigns every lap of the result to its program, swimmer and team when some lap is on another team (laps of
      # lengths the source doesn't list keep the old team otherwise).
      def realign_laps_to_result!(mir_id)
        mir = GogglesDb::MeetingIndividualResult.unscoped.find(mir_id)
        stale_count = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir_id)
                                    .where('team_id IS NULL OR team_id <> ?', mir.team_id).count
        return if stale_count.zero?

        update_sql = bulk_lap_realign_sql(mir)
        sql_log << update_sql
        GogglesDb::Lap.connection.update(update_sql)
        @stats[:laps_team_realigned] += stale_count
      end

      # The results of this meeting still on the old team of a badge moved by Phase 3 (Badge#move_team!), e.g. the
      # rows of the first import absent from the new source: moved to the badge's new team and affiliation, with
      # their laps. Each statement is logged, then run (scoped to the ids found, the badge and the old team).
      #
      # == Params:
      # - moved_badges: [{ 'key', 'badge_id', 'from_team_id' }] of the badges moved by Phase 3
      # - meeting: the committed GogglesDb::Meeting
      def sweep_moved_badge_results!(moved_badges, meeting)
        return if moved_badges.blank? || meeting.nil?

        moved_badges.each do |move|
          badge = GogglesDb::Badge.unscoped.find_by(id: move['badge_id'])
          next unless badge

          mir_ids = GogglesDb::MeetingIndividualResult.unscoped.joins(meeting_program: { meeting_event: :meeting_session })
                                                      .where(meeting_sessions: { meeting_id: meeting.id })
                                                      .where(badge_id: badge.id, team_id: move['from_team_id'])
                                                      .order(:id).pluck(:id)
          next if mir_ids.empty?

          sweep_results_to_badge_team!(badge, mir_ids, from_team_id: move['from_team_id'])
        end
      end

      private

      def resolve_target_mir(target, mir_id_by_import_key:, program_id_by_key:)
        import_key = target['import_key']

        # Prefer the in-memory mapping populated by Main#commit_individual_results_for_program
        target_mir_id = mir_id_by_import_key[import_key]
        if target_mir_id.to_i.positive?
          target_mir = GogglesDb::MeetingIndividualResult.find_by(id: target_mir_id)
          return target_mir if target_mir
        end

        # Fallback: the DataImport row may have been pre-linked to an existing MIR
        data_import_target = GogglesDb::DataImportMeetingIndividualResult.find_by(phase_file_path: source_path, import_key: import_key)
        if data_import_target&.meeting_individual_result_id.to_i.positive?
          target_mir = GogglesDb::MeetingIndividualResult.find_by(id: data_import_target.meeting_individual_result_id)
          return target_mir if target_mir
        end

        # Last resort: locate the MIR by its committed program and stable key data
        target_program_id = program_id_by_key[target['program_key']] || target['meeting_program_id'].to_i
        return nil unless target_program_id.to_i.positive? && data_import_target

        # (whatever the team: the staged row of a new team has no team id, and a swimmer swims for one team per meeting)
        GogglesDb::MeetingIndividualResult.find_by(
          meeting_program_id: target_program_id,
          swimmer_id: data_import_target.swimmer_id,
          minutes: data_import_target.minutes,
          seconds: data_import_target.seconds,
          hundredths: data_import_target.hundredths
        )
      end

      def planned_team_change?(reassignment, source_mir, data_import_mir)
        reassignment['team_change'] == true && reassignment['from_team_id'].to_i == source_mir.team_id.to_i &&
          reassignment['team_key'].to_s == data_import_mir.team_key.to_s
      end

      def bulk_lap_realign_sql(mir)
        connection = GogglesDb::Lap.connection
        changes = {
          meeting_program_id: mir.meeting_program_id,
          swimmer_id: mir.swimmer_id,
          team_id: mir.team_id
        }
        set_clause = changes.map do |column, value|
          "#{connection.quote_column_name(column)}=#{connection.quote(value)}"
        end.join(', ')
        "UPDATE #{connection.quote_table_name(GogglesDb::Lap.table_name)}
  " \
          "SET #{set_clause}
  WHERE meeting_individual_result_id = #{connection.quote(mir.id)};"
      end

      def replace_target_laps_for_timing_change!(target, target_mir)
        return if target['timing_exact'] != false

        imported_lengths = GogglesDb::DataImportLap.where(parent_import_key: target['import_key'], phase_file_path: source_path)
                                                   .pluck(:length_in_meters).compact.uniq
        stale_scope = GogglesDb::Lap.where(meeting_individual_result_id: target_mir.id)
        stale_scope = stale_scope.where.not(length_in_meters: imported_lengths) if imported_lengths.any?
        stale_ids = stale_scope.pluck(:id)
        return if stale_ids.empty?

        stale_scope.delete_all
        stats[:laps_deleted] += stale_ids.size
        where_clause = stale_ids.size == 1 ? "id = #{stale_ids.first}" : "id IN (#{stale_ids.join(', ')})"
        sql_log << "DELETE FROM laps WHERE #{where_clause};"
      end

      def move_laps_to_target(source_mir, target_mir)
        target_lengths = GogglesDb::Lap.where(meeting_individual_result_id: target_mir.id).distinct.pluck(:length_in_meters)
        movable_scope = GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id)
        movable_scope = movable_scope.where.not(length_in_meters: target_lengths) if target_lengths.any?
        moved_lap_ids = movable_scope.pluck(:id)
        return moved_lap_ids if moved_lap_ids.empty?

        changes = {
          meeting_individual_result_id: target_mir.id,
          meeting_program_id: target_mir.meeting_program_id,
          swimmer_id: target_mir.swimmer_id,
          team_id: target_mir.team_id
        }
        merge_sql = bulk_lap_merge_sql(source_mir.id, target_lengths, changes)
        sql_log << merge_sql
        GogglesDb::Lap.connection.update(merge_sql)

        stats[:laps_merged] += moved_lap_ids.size
        moved_lap_ids.each do |lap_id|
          logger.log_success(entity_type: 'Lap', entity_id: lap_id, action: 'merged')
        end
        moved_lap_ids
      end

      def bulk_lap_merge_sql(source_mir_id, target_lengths, changes)
        connection = GogglesDb::Lap.connection
        set_clause = changes.map do |column, value|
          "#{connection.quote_column_name(column)}=#{connection.quote(value)}"
        end.join(', ')
        conditions = ["#{connection.quote_column_name('meeting_individual_result_id')}=#{connection.quote(source_mir_id)}"]
        if target_lengths.any?
          quoted_lengths = target_lengths.map { |length| connection.quote(length) }.join(', ')
          conditions << "#{connection.quote_column_name('length_in_meters')} NOT IN (#{quoted_lengths})"
        end

        "UPDATE #{connection.quote_table_name(GogglesDb::Lap.table_name)}\r\n  " \
          "SET #{set_clause}\r\n  WHERE #{conditions.join(' AND ')};"
      end

      def delete_remaining_source_laps!(source_mir, moved_lap_ids)
        remaining_scope = GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id)
        remaining_scope = remaining_scope.where.not(id: moved_lap_ids) if moved_lap_ids.any?
        remaining_ids = remaining_scope.pluck(:id)
        return if remaining_ids.empty?

        remaining_scope.delete_all
        stats[:laps_deleted] += remaining_ids.size

        where_clause = remaining_ids.size == 1 ? "id = #{remaining_ids.first}" : "id IN (#{remaining_ids.join(', ')})"
        sql_log << "DELETE FROM laps WHERE #{where_clause};"
      end

      def delete_source_mir!(source_mir, merged: false)
        GogglesDb::MeetingIndividualResult.where(id: source_mir.id).delete_all
        action = merged ? 'merged (laps moved, source deleted)' : 'deleted'
        stats_key = merged ? :mirs_merged : :mirs_deleted
        stats[stats_key] += 1
        sql_log << "DELETE FROM meeting_individual_results WHERE id = #{source_mir.id};"
        logger.log_success(entity_type: 'MIR', entity_id: source_mir.id, action: action)
      end

      def delete_source_mir_and_laps!(source_mir)
        lap_scope = GogglesDb::Lap.where(meeting_individual_result_id: source_mir.id)
        lap_count = lap_scope.count
        lap_scope.delete_all
        stats[:laps_deleted] += lap_count
        where_clause = "= #{source_mir.id}"
        sql_log << "DELETE FROM laps WHERE meeting_individual_result_id #{where_clause};" if lap_count.positive?
        delete_source_mir!(source_mir)
      end

      def sweep_results_to_badge_team!(badge, mir_ids, from_team_id:)
        connection = GogglesDb::MeetingIndividualResult.connection
        id_list = mir_ids.map(&:to_i).join(', ')
        mir_sql = "UPDATE `meeting_individual_results`\r\n  " \
                  "SET `team_id`=#{connection.quote(badge.team_id)}, `team_affiliation_id`=#{connection.quote(badge.team_affiliation_id)}\r\n  " \
                  "WHERE `id` IN (#{id_list}) AND `badge_id`=#{badge.id.to_i} AND `team_id`=#{from_team_id.to_i};"
        sql_log << mir_sql
        connection.update(mir_sql)
        @stats[:mirs_team_swept] += mir_ids.size
        mir_ids.each { |id| logger.log_success(entity_type: 'MIR', entity_id: id, action: "moved with badge #{badge.id} to team #{badge.team_id}") }

        lap_count = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir_ids)
                                  .where('team_id IS NULL OR team_id <> ?', badge.team_id).count
        return if lap_count.zero?

        lap_sql = "UPDATE `laps`\r\n  SET `team_id`=#{connection.quote(badge.team_id)}\r\n  WHERE `meeting_individual_result_id` IN (#{id_list});"
        sql_log << lap_sql
        connection.update(lap_sql)
        @stats[:laps_team_realigned] += lap_count
      end
    end
  end
end
