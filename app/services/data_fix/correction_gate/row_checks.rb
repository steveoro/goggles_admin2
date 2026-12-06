# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::RowChecks
    #
    # The checks of one kind of result (individual results or relays) between the report of
    # PdfResults::DbComparison (its pairs and one-sided rows) and the commit plan of the staged rows (Plan):
    #
    # - '<kind>_targets': every DB row the report pairs is targeted by exactly one staged row (bound, or reassigned
    #   by the reconciler), of the same event and the same time as the PDF row of the pair, and is not deleted;
    # - '<kind>_creates': the staged rows the commit creates are exactly the rows only in the PDF (CreateMatch);
    # - '<kind>_untouched': the DB rows only in the DB are targeted by no staged row (the commit leaves them alone, or
    #   deletes them in purge mode, listed in the outcome), and no staged row targets a DB row the report does not know;
    # - '<kind>_moves': MoveCheck;
    # - '<kind>_teams': no targeted DB row changes team.
    #
    class RowChecks
      attr_reader :kind, :pairs, :plan, :db

      # +kind+: 'individual' | 'relay'; +report+: PdfResults::DbComparison::Report; +plan+: Plan; +db+: the DbIndex
      # entries of the kind.
      def initialize(kind:, report:, plan:, db:)
        @kind = kind
        @pairs = report.pairs.select { |pair| pair[:type] == kind }
        @only_pdf = report.only_in_pdf.select { |row| row[:type] == kind }
        @only_db_ids = report.only_in_db.select { |row| row[:type] == kind }.to_set { |row| row[id_key] }
        @plan = plan
        @db = db
      end

      def call
        [
          Problem.check("#{kind}_targets", target_problems), Problem.check("#{kind}_creates", create_problems),
          Problem.check("#{kind}_untouched", untouched_problems), Problem.check("#{kind}_moves", MoveCheck.new(self).problems),
          Problem.check("#{kind}_teams", team_problems)
        ]
      end

      def creates
        @creates ||= CreateMatch.new(plan.created, @only_pdf, relay: kind == 'relay')
      end

      def id_key = kind == 'relay' ? :mrr_id : :mir_id

      # The paired rows targeted by exactly one staged row: [[pair, staged row, DB row], ...].
      def single_targets
        pairs.filter_map do |pair|
          rows = plan.targets.fetch(pair[id_key], [])
          db_row = db[pair[id_key]]
          [pair, rows.first, db_row] if rows.one? && db_row
        end
      end

      private

      def target_problems
        deleted = plan.deleted_ids.to_set
        pairs.flat_map do |pair|
          id = pair[id_key]
          rows = plan.targets.fetch(id, [])
          next [Problem.row(:deleted, id:, pair:)] if deleted.include?(id)
          next [Problem.row(rows.empty? ? :untargeted : :targeted_twice, id:, pair:, detail: rows.pluck(:import_key).join(', '))] unless rows.one?

          mismatch_problems(pair, rows.first)
        end
      end

      def mismatch_problems(pair, staged)
        id = pair[id_key]
        list = []
        list << Problem.row(:event_mismatch, id:, pair:, staged:, detail: staged[:event]) if staged[:event] != pair[:event]
        list << Problem.row(:time_mismatch, id:, pair:, staged:, detail: Problem.time(staged[:time]) || '-') if Problem.time(staged[:time]) != pair[:time]
        list
      end

      def create_problems
        creates.extra_creates.map { |row| Problem.row(:created_not_in_pdf, staged: row) } +
          creates.missing.map { |row| Problem.row(:not_created, pair: row) }
      end

      def untouched_problems
        known = pairs.to_set { |pair| pair[id_key] } | @only_db_ids
        touched = plan.targets.flat_map do |id, rows|
          next [] if known.include?(id) && @only_db_ids.exclude?(id)

          rows.map { |row| Problem.row(@only_db_ids.include?(id) ? :touched_only_db : :unknown_target, id:, staged: row, db_row: db[id]) }
        end
        touched + deletion_problems(known)
      end

      def deletion_problems(known)
        plan.deleted_ids.filter_map do |id|
          next Problem.row(:unknown_target, id:, db_row: db[id], detail: 'delete') unless known.include?(id)

          Problem.row(:deleted_without_purge, id:, db_row: db[id]) unless plan.purge_enabled?
        end
      end

      def team_problems
        single_targets.filter_map do |pair, staged, db_row|
          next unless plan.team_change?(staged, db_row)

          Problem.row(:team_change, id: pair[id_key], pair:, staged:, db_row:, detail: "#{db_row[:team_id]} → #{staged[:team_id] || staged[:team_key]}")
        end
      end
    end
  end
end
