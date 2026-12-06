# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::IndividualPlan
    #
    # The commit plan of the staged individual results (see Plan), read as Import::Committers::Main reads it in
    # #prepare_overwrite_deletions!: the overwrite block of the Phase 5 file ('_meta.individual_result_overwrite') and
    # DataFix::IndividualResultOverwriteReconciler.commit_plan_for with its correction and purge switches:
    # - 'reassign_targets' { MIR id => { 'import_key', 'team_change', ... } }: the MIR is corrected in place with the
    #   staged row of that import key (+:via+ 'reassign');
    # - 'delete_ids' and the keys of 'merge_targets': the MIRs deleted (purge mode only).
    # A stored snapshot the reconciler refuses (stale, outdated) makes #error a message: the commit would refuse it.
    #
    class IndividualPlan < Plan
      EMPTY_PLAN = { 'delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {} }.freeze

      # +rows+: Staged#individuals; +overwrite+: the raw '_meta.individual_result_overwrite' block (or nil);
      # +import_rows+: the staged DataImportMeetingIndividualResult records (the reconciler discovers on them).
      def initialize(rows, overwrite:, meeting_id:, import_rows:)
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
        row[:via] == 'reassign' ? row[:team_change] == true : super
      end

      protected

      def extra_targets
        by_key = rows.index_by { |row| row[:import_key] }
        plan['reassign_targets'].filter_map do |mir_id, target|
          row = by_key[target['import_key']]
          [mir_id, row.merge(via: 'reassign', team_change: target['team_change'] == true)] if row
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

        outdated = DataFix::OverwriteMetadata.outdated_snapshot_error(@raw)
        return refused(outdated) if outdated

        DataFix::IndividualResultOverwriteReconciler.commit_plan_for(
          meeting_id: @meeting_id, import_rows: @import_rows, snapshot: @overwrite['snapshot'],
          correction_enabled: correction_enabled?, purge_enabled: purge_enabled?
        )
      rescue ArgumentError => e
        refused(e.message)
      end

      # The block normalised as the commit normalises it (nil, with #error, when the commit would raise on it).
      def normalized(raw)
        DataFix::OverwriteMetadata.normalize_overwrite(raw) if raw.is_a?(Hash)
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
