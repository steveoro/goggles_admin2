# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Outcome
    #
    # The expected outcome of the commit (plain data, string keys), from the commit plans and the staging:
    #
    # - 'individual' / 'relays': 'updated' (DB rows written over by one staged row), 'changed' (those with a value
    #   that differs) and 'by_field' ({ field => rows }, FIELDS; 'program' = moved), 'moved' and 'moved_by'
    #   ({ reason => rows }, MoveCheck.reasons), 'created', 'deleted' with 'deleted_ids' (the first
    #   MAX_DELETED_IDS), 'untouched' (DB rows of the meeting the commit leaves alone); 'laps_added' for the
    #   individual results (#laps_added), 'relay_swimmers_added' and 'relay_laps_added' for the relays (staged rows
    #   bound to no existing row; laps only when they carry a time);
    # - 'entities': EntityChecks#counts.
    #
    module Outcome
      FIELDS = %w[rank timing disqualified dsq_notes out_of_race standard_points team program].freeze
      MAX_DELETED_IDS = 50
      # Staged / DB row values compared as they are => their FIELDS name.
      PLAIN_FIELDS = { rank: 'rank', time: 'timing', dsq: 'disqualified', out_of_race: 'out_of_race' }.freeze

      module_function

      # +individual+ / +relays+: RowChecks; +staged+: Staged; +entities+: EntityChecks; +lap_lengths+:
      # DbIndex#lap_lengths.
      def build(individual:, relays:, staged:, entities:, lap_lengths:)
        {
          'individual' => for_kind(individual).merge('laps_added' => laps_added(individual.plan, staged.laps, lap_lengths)),
          'relays' => for_kind(relays).merge('relay_swimmers_added' => staged.relay_legs_added.size, 'relay_laps_added' => staged.relay_laps_added),
          'entities' => entities.counts
        }
      end

      # The staged laps the commit adds (Import::Committers::Lap: a lap of a length the result does not hold yet; every
      # lap of a created result).
      def laps_added(plan, laps, lap_lengths)
        target_of = plan.targets.each_with_object({}) { |(id, rows), map| rows.each { |row| map[row[:import_key]] = id } }
        laps.count do |lap|
          id = target_of[lap[:parent_key]]
          id.nil? || lap_lengths.fetch(id, Set.new).exclude?(lap[:length])
        end
      end

      def for_kind(checks)
        plan = checks.plan
        targets = single_targets(plan, checks.db)
        changes = targets.map { |staged, db_row| changed_fields(staged, db_row, plan) }
        deleted = plan.deleted_ids
        changes_summary(changes).merge(
          'updated' => targets.size, 'moved_by' => moved_by(targets), 'created' => plan.created.size, 'deleted' => deleted.size,
          'deleted_ids' => deleted.first(MAX_DELETED_IDS), 'untouched' => (checks.db.keys - plan.targets.keys - deleted).size
        )
      end

      # [[staged row, DB row], ...] of the DB rows written over by one staged row.
      def single_targets(plan, db)
        plan.targets.filter_map { |id, rows| [rows.first, db[id]] if rows.one? && db[id] }
      end

      # 'changed', 'by_field' and 'moved' of the changed field lists.
      def changes_summary(changes)
        by_field = FIELDS.index_with { |field| changes.count { |list| list.include?(field) } }.select { |_field, count| count.positive? }
        { 'changed' => changes.count(&:any?), 'by_field' => by_field, 'moved' => by_field.fetch('program', 0) }
      end

      # The FIELDS the commit changes on +db_row+ with +staged+ (the update rules of
      # Import::Committers::ResultUpdateRules for a PDF source: the notes of a row that is not disqualified follow the
      # staged note, a disqualified row keeps its stored note when none is staged, points only when positive). A flag
      # change ('disqualified': a no-show stored as disqualified by an older import) is a change, never a problem.
      def changed_fields(staged, db_row, plan)
        list = PLAIN_FIELDS.filter_map { |key, field| field if staged[key] != db_row[key] }
        list << 'dsq_notes' if notes_change?(staged, db_row)
        list << 'standard_points' if points_change?(staged, db_row)
        list << 'team' if plan.team_change?(staged, db_row)
        list << 'program' if MoveCheck.reasons(staged, db_row).any?
        FIELDS & list
      end

      def notes_change?(staged, db_row)
        return staged[:notes] != db_row[:notes] unless staged[:dsq]

        staged[:notes].present? && staged[:notes] != db_row[:notes]
      end

      def points_change?(staged, db_row)
        staged[:points].present? && (db_row[:points].nil? || (staged[:points] - db_row[:points]).abs >= 0.01)
      end

      def moved_by(targets)
        targets.flat_map { |staged, db_row| MoveCheck.reasons(staged, db_row) }.tally
      end
    end
  end
end
