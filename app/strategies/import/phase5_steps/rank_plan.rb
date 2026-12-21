# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RankPlan
    #
    # One staged program of Import::Phase5Steps::ProgramRanks: +kind+ ('individual' / 'relay'), +program_key+, its
    # staged +rows+, +printed+ / +computed+ (each row => its printed / competition rank), +status+ (:consistent,
    # :recomputed, :unverified or :kept (FINA/LEN: printed ranks kept)) and +missing+ (the DB ids found by the RankGuard).
    #
    RankPlan = Data.define(:kind, :program_key, :rows, :printed, :computed, :status, :missing) do
      # The rank +row+ must hold: 0 when not valid for ranking, the computed one in a recomputed program, else the
      # printed one.
      def target(row)
        computed[row].zero? || status == :recomputed ? computed[row] : printed[row]
      end

      # [[target rank, row id]] of the rows whose staged rank differs from their target.
      def changes
        rows.filter_map { |row| [target(row), row.id] if row.rank.to_i != target(row) }
      end

      # The valid rows whose printed rank is not the computed one, in computed order.
      def mismatched_rows
        rows.select { |row| computed[row].positive? && printed[row] != computed[row] }
            .sort_by { |row| [computed[row], row.import_key.to_s] }
      end

      # The entry of the 'recomputed' / 'unverified' lists (the first +rows_limit+ mismatched rows).
      def list_entry(rows_limit)
        mismatched = mismatched_rows
        { 'program_key' => program_key, 'relay' => kind == 'relay', 'rows_count' => mismatched.size,
          'rows' => mismatched.first(rows_limit).map do |row|
            { 'import_key' => row.import_key, 'name' => RankNotes.label_of(kind, row), 'time' => row.to_timing.to_s,
              'printed' => printed[row], 'computed' => computed[row] }
          end }
      end
    end
  end
end
