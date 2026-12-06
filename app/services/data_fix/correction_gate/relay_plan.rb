# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::RelayPlan
    #
    # The commit plan of the staged relay results (see Plan), read as Import::Committers::RelayOverwrite#prepare! reads
    # it: a staged relay is bound by id to an existing MRR (Phase 5, 'meeting_relay_result_id': updated in place) or
    # created, and the relay overwrite block of the Phase 5 file ('_meta.relay_result_overwrite',
    # DataFix::RelayResultOverwriteReconciler.commit_plan_for with its correction and purge switches) adds:
    # - 'reassign_targets' { MRR id => { 'import_key', ... } }: the MRR is corrected in place with the staged relay of
    #   that import key, i.e. moved to the program of the staged relay (+:via+ 'reassign'; a relay never changes team);
    # - 'delete_ids' and the keys of 'merge_targets': the MRRs deleted (purge mode only).
    # A stored snapshot the reconciler refuses (stale, outdated) makes #error a message: the commit would refuse it.
    #
    class RelayPlan < Plan
      EMPTY_PLAN = { 'delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {} }.freeze
      META_KEY = DataFix::OverwriteMetadata::RELAY_META_KEY

      # +rows+: Staged#relays; +overwrite+: the raw '_meta.relay_result_overwrite' block (or nil); +import_rows+: the
      # staged DataImportMeetingRelayResult records (the reconciler discovers on them).
      def initialize(rows, overwrite: nil, meeting_id: nil, import_rows: [])
        super(rows)
        @raw = overwrite
        @overwrite = normalized(overwrite)
        @meeting_id = meeting_id
        @import_rows = import_rows
      end

      def correction_enabled? = DataFix::OverwriteMetadata.correction_enabled?(@overwrite)

      def purge_enabled? = DataFix::OverwriteMetadata.purge_enabled?(@overwrite)

      def error
        plan
        @error
      end

      def deleted_ids
        (plan['delete_ids'] + plan['merge_targets'].keys).map(&:to_i).uniq
      end

      def team_change?(row, db_row)
        row[:via] == 'reassign' ? false : super
      end

      protected

      def extra_targets
        by_key = rows.index_by { |row| row[:import_key] }
        plan['reassign_targets'].filter_map do |mrr_id, target|
          row = by_key[target['import_key']]
          [mrr_id, row.merge(via: 'reassign', team_change: false)] if row
        end
      end

      private

      def plan
        @plan ||= load_plan
      end

      # (a block that is no Hash is ignored, as the commit ignores it)
      def load_plan
        return EMPTY_PLAN unless @raw.is_a?(Hash)
        return refused(@read_error) if @read_error
        return EMPTY_PLAN unless correction_enabled? || purge_enabled?

        outdated = DataFix::OverwriteMetadata.outdated_snapshot_error(@raw, key: META_KEY)
        return refused(outdated) if outdated

        DataFix::RelayResultOverwriteReconciler.commit_plan_for(
          meeting_id: @meeting_id, import_rows: @import_rows, snapshot: @overwrite['snapshot'],
          correction_enabled: correction_enabled?, purge_enabled: purge_enabled?
        )
      rescue ArgumentError => e
        refused(e.message)
      end

      # The block normalised as the commit normalises it (nil, with #error, when the commit would raise on it).
      def normalized(raw)
        DataFix::OverwriteMetadata.normalize_overwrite(raw, key: META_KEY) if raw.is_a?(Hash)
      rescue ArgumentError, JSON::JSONError => e
        @read_error = e.message
        nil
      end

      def refused(message)
        @error = message
        EMPTY_PLAN
      end
    end
  end
end
