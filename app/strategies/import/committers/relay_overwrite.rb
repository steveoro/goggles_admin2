# frozen_string_literal: true

module Import
  module Committers
    #
    # = RelayOverwrite
    #
    # Phase 6 collaborator of Import::Committers::Main (through the RelayResults mixin) applying the relay overwrite
    # plan of Phase 5 (DataFix::RelayResultOverwriteReconciler.commit_plan_for, '_meta.relay_result_overwrite'), the
    # relay twin of IndividualOverwrite:
    # - corrections in place ('reassign_targets', correction mode): the staged relay of the target import key updates
    #   the stored relay instead of creating a new one (RelayResults sets its 'meeting_relay_result_id' before the
    #   update, after #reassignment_error): the update moves it to the staged program (created first when new), its
    #   relay swimmers are matched by relay order and its relay laps follow by id;
    # - deletions ('delete_ids', purge mode, merge off), before the Phase 5 entities: relay laps, relay swimmers, then
    #   the relay (#delete_candidates!);
    # - merges ('merge_targets', purge mode, the default of a provable duplicate), after the Phase 5 entities: the
    #   relay laps of the duplicate move to the leg of the same relay order of the relay its staged twin was committed
    #   to, for the lengths that leg lacks (the staged relay brings its own legs: the duplicate has none, or the same
    #   swimmers); then the duplicate is deleted with what is left (#merge_candidates!).
    # #prepare! reads the plan before anything is written and fails closed (outdated or stale snapshot, deletions of a
    # referenced relay: RelayResultReferences); it logs the replay guard of the deletions and records the programs the
    # moved and deleted relays leave (#programs_losing_relays, swept by Main with ProgramSweeper).
    #
    # Every statement is logged before it runs locally, the same text (the log is replayed on production: same ids).
    # Stats: mrrs_reassigned, mrrs_deleted, mrrs_merged, mrss_deleted, relay_laps_deleted, relay_laps_merged.
    #
    # @author Steve A.
    #
    class RelayOverwrite
      META_KEY = DataFix::OverwriteMetadata::RELAY_META_KEY
      EMPTY_PLAN = { 'delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {} }.freeze

      attr_reader :sql_log, :stats, :logger, :plan, :programs_losing_relays

      # == Params:
      # - sql_log, stats, logger: the shared objects of Import::Committers::Main
      def initialize(sql_log:, stats:, logger:)
        @sql_log = sql_log
        @stats = stats
        @logger = logger
        @plan = EMPTY_PLAN
        @reassign_by_import_key = {}
        @programs_losing_relays = []
      end

      # Reads the relay overwrite block of +phase5_data+ and builds the plan (nothing without a block or with both
      # modes off). Raises before any write for a snapshot older than the current version, a stale one (ArgumentError
      # of the snapshot layer) or deletions of a referenced relay. Returns self.
      def prepare!(phase5_data:, meeting_id:, source_path:)
        raw = phase5_data&.dig('_meta', META_KEY)
        overwrite = raw.is_a?(Hash) ? DataFix::OverwriteMetadata.normalize_overwrite(raw, key: META_KEY) : nil
        correction = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
        purge = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
        return self unless overwrite.is_a?(Hash) && (correction || purge)

        outdated = DataFix::OverwriteMetadata.outdated_snapshot_error(raw, key: META_KEY)
        raise StandardError, outdated if outdated

        @plan = DataFix::RelayResultOverwriteReconciler.commit_plan_for(
          meeting_id:, import_rows: DataFix::RelayResultOverwriteReconciler.staged_rows(source_path), snapshot: overwrite['snapshot'],
          correction_enabled: correction, purge_enabled: purge
        )
        @reassign_by_import_key = plan['reassign_targets'].to_h { |source_id, target| [target['import_key'], target.merge('source_mrr_id' => source_id.to_i)] }
        prepare_side_effects!
        self
      end

      # The planned correction of the staged relay +import_key+ (its target, with 'source_mrr_id'), or nil.
      def reassignment_for(import_key) = @reassign_by_import_key[import_key]

      # { stored relay id => staged import key } of the planned corrections.
      def reassigned_ids = @reassign_by_import_key.to_h { |import_key, target| [target['source_mrr_id'], import_key] }

      # The stored relays the plan deletes (deletions and merges).
      def deleted_ids = (plan['delete_ids'] + plan['merge_targets'].keys).map(&:to_i).uniq

      # Checks a planned correction against the staged relay it is applied to: the details of the first failed check,
      # nil when valid (the caller raises its preflight error). A relay never changes team.
      def reassignment_error(reassignment, data_import_mrr, program_id)
        source_id = reassignment['source_mrr_id'].to_i
        source = GogglesDb::MeetingRelayResult.unscoped.find_by(id: source_id)
        return "relay overwrite source MRR #{source_id} not found" unless source
        if source.team_id.to_i != data_import_mrr.team_id.to_i
          return "relay overwrite source MRR #{source_id} team mismatch (team #{source.team_id} -> #{data_import_mrr.team_id.inspect})"
        end
        return "relay overwrite source MRR #{source_id} already belongs to target program #{program_id}" if source.meeting_program_id.to_i == program_id.to_i
        return 'staged relay timing changed after reconciliation planning' if reassignment['timing'].to_s != data_import_mrr.to_timing.to_s
        return nil unless data_import_mrr.meeting_relay_result_id.to_i.positive?

        "staged relay already bound to MRR #{data_import_mrr.meeting_relay_result_id}, planned correction of MRR #{source_id}"
      end

      # Counts and logs the correction of the stored relay +mrr_id+ (moved and updated by the relay committer).
      def record_reassigned!(mrr_id, reassignment)
        bump!(:mrrs_reassigned)
        logger.log_success(entity_type: 'MRR', entity_id: mrr_id, action: "moved from program #{reassignment['from_program_id']} (relay correction)")
      end

      # Deletes the relays of the plan's 'delete_ids' (before the Phase 5 entities).
      def delete_candidates! = delete_relays!(plan['delete_ids'].map(&:to_i))

      # Merges the provable duplicates of the plan's 'merge_targets' into the relays their staged twins were committed
      # to (after the Phase 5 entities; see the class comment). Without that relay, the duplicate is deleted.
      #
      # == Params:
      # - mrr_id_by_import_key: { staged import key => committed MRR id } of this commit
      def merge_candidates!(mrr_id_by_import_key:)
        return if plan['merge_targets'].blank?

        counters = RelayCounters.new(sql_log:)
        plan['merge_targets'].each do |source_id, target|
          source = GogglesDb::MeetingRelayResult.unscoped.find_by(id: source_id)
          next Rails.logger.warn("[RelayOverwrite] Merge source MRR #{source_id} not found, skipping") unless source

          target_mrr = merge_target_relay(target, mrr_id_by_import_key)
          move_relay_laps!(source, target_mrr, counters) if target_mrr
          delete_relays!([source.id], merged: target_mrr.present?)
        end
        counters.flush!
      end

      private

      # The checks and records of the plan before any write (see #prepare!).
      def prepare_side_effects!
        references = RelayResultReferences.error_message(deleted_ids)
        raise StandardError, "Relay overwrite deletions refused: #{references}" if references

        guard_sql = RelayResultReferences.guard_sql(deleted_ids)
        sql_log.push('-- Relay overwrite deletions: replay guard (stops when a row references a deleted relay)', guard_sql) if guard_sql
        leaving = deleted_ids + reassigned_ids.keys
        @programs_losing_relays = leaving.empty? ? [] : GogglesDb::MeetingRelayResult.unscoped.where(id: leaving).distinct.pluck(:meeting_program_id)
      end

      def merge_target_relay(target, mrr_id_by_import_key)
        target_id = mrr_id_by_import_key[target['import_key']] || target['target_mrr_id']
        target_id.to_i.positive? ? GogglesDb::MeetingRelayResult.unscoped.find_by(id: target_id) : nil
      end

      # The relay laps of each leg of +source+ move to the one leg of +target+ with the same relay order, for the
      # lengths that leg lacks (one logged UPDATE per leg).
      def move_relay_laps!(source, target, counters)
        source_legs = GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: source.id).pluck(:id, :relay_order)
        return if source_legs.empty?

        target_legs = GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: target.id).pluck(:id, :relay_order, :swimmer_id)
                                                    .group_by { |_id, order, _swimmer| order.to_i }
        source_legs.each do |leg_id, order|
          legs = target_legs[order.to_i]
          next unless legs&.one?

          move_leg_laps!(leg_id, legs.first, target, counters)
        end
      end

      def move_leg_laps!(leg_id, target_leg, target, counters)
        target_leg_id, _order, swimmer_id = target_leg
        lengths = GogglesDb::RelayLap.unscoped.where(meeting_relay_swimmer_id: target_leg_id).distinct.pluck(:length_in_meters)
        scope = GogglesDb::RelayLap.unscoped.where(meeting_relay_swimmer_id: leg_id)
        scope = scope.where.not(length_in_meters: lengths) if lengths.any?
        count = scope.count
        return if count.zero?

        condition = lengths.any? ? " AND `length_in_meters` NOT IN (#{lengths.map(&:to_i).join(', ')})" : ''
        sql = "UPDATE `relay_laps` SET `meeting_relay_result_id`=#{target.id.to_i}, `meeting_relay_swimmer_id`=#{target_leg_id.to_i}, " \
              "`swimmer_id`=#{swimmer_id.to_i}, `team_id`=#{target.team_id.to_i} WHERE `meeting_relay_swimmer_id`=#{leg_id.to_i}#{condition};"
        run!(sql)
        bump!(:relay_laps_merged, count)
        counters.touch_leg!(target_leg_id)
      end

      # Deletes the relays +ids+ in foreign key order: their relay laps (by relay or by leg), relay swimmers, then the
      # relays; each statement logged, then run.
      def delete_relays!(ids, merged: false)
        return if ids.empty?

        list = ids.size == 1 ? "= #{ids.first.to_i}" : "IN (#{ids.map(&:to_i).join(', ')})"
        leg_ids = GogglesDb::MeetingRelaySwimmer.unscoped.where(meeting_relay_result_id: ids).pluck(:id)
        lap_count = GogglesDb::RelayLap.unscoped.where(meeting_relay_result_id: ids).or(GogglesDb::RelayLap.unscoped.where(meeting_relay_swimmer_id: leg_ids)).count
        if lap_count.positive?
          run!("DELETE FROM `relay_laps` WHERE `meeting_relay_result_id` #{list} OR `meeting_relay_swimmer_id` IN " \
               "(SELECT `id` FROM `meeting_relay_swimmers` WHERE `meeting_relay_result_id` #{list});")
        end
        run!("DELETE FROM `meeting_relay_swimmers` WHERE `meeting_relay_result_id` #{list};") if leg_ids.any?
        run!("DELETE FROM `meeting_relay_results` WHERE `id` #{list};")
        bump!(:relay_laps_deleted, lap_count)
        bump!(:mrss_deleted, leg_ids.size)
        bump!(merged ? :mrrs_merged : :mrrs_deleted, ids.size)
        ids.each { |id| logger.log_success(entity_type: 'MRR', entity_id: id, action: merged ? 'merged (duplicate deleted, relay laps moved)' : 'deleted') }
      end

      def run!(sql)
        sql_log << sql
        GogglesDb::MeetingRelayResult.connection.execute(sql)
      end

      def bump!(key, count = 1) = (stats[key] = stats[key].to_i + count)
    end
  end
end
