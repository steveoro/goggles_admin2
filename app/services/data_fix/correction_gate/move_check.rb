# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::MoveCheck
    #
    # The '<kind>_moves' check of RowChecks: the DB rows the commit moves to another program are exactly the paired
    # rows whose category or gender differs in the report.
    #
    # A targeted row moves when its staged program (the program key of the staged row) differs from the program of
    # the DB row (.reasons: 'category', 'gender', 'session', or 'program' for another program with the same three).
    # For each paired row targeted by one staged row, the reasons other than 'session' / 'program' must equal the
    # report's differences among 'category' and 'gender':
    # - 'difference_not_moved': the report shows a category / gender difference the commit leaves in place;
    # - 'moved_without_difference': the commit moves a row the report finds in the right category and gender;
    # - 'move_mismatch': both move, for different reasons;
    # - 'session_move': a move to another session (or to another program of the same category and gender): the PDF
    #   prints no session, so the report cannot confirm it (an operator decision).
    #
    class MoveCheck
      REPORT_FIELDS = %w[category gender].freeze
      UNCONFIRMED = %w[session program].freeze

      # The move reasons of +staged+ (a Staged row) over +db_row+ (a DbIndex entry): [] when it stays in its program.
      def self.reasons(staged, db_row)
        list = %i[category gender].select { |key| differs?(staged[key], db_row[key]) }.map(&:to_s)
        list << 'session' if differs?(staged[:session_order], db_row[:session_order])
        list << 'program' if list.empty? && differs?(staged[:program_id], db_row[:program_id])
        list
      end

      # True when both values are present and differ.
      def self.differs?(value, other) = value.present? && other.present? && value != other

      # +checks+: the RowChecks of the kind.
      def initialize(checks)
        @checks = checks
      end

      def problems
        @checks.single_targets.filter_map do |pair, staged, db_row|
          reasons = self.class.reasons(staged, db_row)
          problem = problem_for(reasons, Array(pair[:differences]) & REPORT_FIELDS)
          Problem.row(problem, id: pair[@checks.id_key], pair:, staged:, db_row:, detail: reasons.join(', ')) if problem
        end
      end

      private

      def problem_for(reasons, expected)
        return :session_move if reasons.intersect?(UNCONFIRMED)

        moved = reasons - UNCONFIRMED
        return if moved.sort == expected.sort
        return :difference_not_moved if moved.empty?

        expected.empty? ? :moved_without_difference : :move_mismatch
      end
    end
  end
end
