# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Plan
    #
    # What the Phase 6 commit will do with the staged rows of one kind (individual results or relays), read without
    # running anything. Base of IndividualPlan and RelayPlan; a subclass gives #extra_targets, #deleted_ids,
    # #purge_enabled? and #error.
    #
    # - #targets: { DB id => [staged row, ...] }: the rows the commit writes over an existing DB row, each marked with
    #   +:via+ ('bound': Phase 5 bound it by id; 'reassign': the overwrite reconciler corrects that DB row in place);
    # - #created: the staged rows that become new DB rows (neither bound nor a reassignment target);
    # - #deleted_ids: the DB rows the commit deletes (only with purge mode on);
    # - #team_change?(row, db_row): true when the commit moves the DB row to another team.
    #
    class Plan
      attr_reader :rows

      # +rows+: Staged#individuals or Staged#relays.
      def initialize(rows)
        @rows = rows
      end

      def targets
        @targets ||= begin
          map = Hash.new { |hash, key| hash[key] = [] }
          rows.each { |row| map[row[:bound_id]] << row.merge(via: 'bound') if row[:bound_id] }
          extra_targets.each { |id, row| map[id.to_i] << row }
          map
        end
      end

      def created
        @created ||= begin
          taken = targets.values.flatten.to_set { |row| row[:import_key] }
          rows.reject { |row| taken.include?(row[:import_key]) }
        end
      end

      def deleted_ids = []

      def purge_enabled? = false

      # A message when the plan cannot be read (the commit would refuse it), else nil.
      def error = nil

      def team_change?(row, db_row)
        row[:team_id].to_i != db_row[:team_id].to_i
      end

      protected

      # [[DB id, staged row marked with +:via+], ...] besides the bound rows.
      def extra_targets = []
    end
  end
end
