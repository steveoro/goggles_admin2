# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PairStatus
  #
  # (0.20.48) The status of a row of a year pair, the one vocabulary of the pair's counts and status filter:
  # - pending: something local waits (a source in Data-Fix, a prepare, a review, SQL to push);
  # - missing: nothing in the DB for a meeting already swum (or with no date);
  # - upcoming: nothing in the DB yet for a meeting dated after today;
  # - in: results in the DB, nothing waiting;
  # - cancelled: the calendar row or the meeting is cancelled.
  # A row of the board's FIN season keeps its state (StateResolver) and gets its status from it (#for_board_row); the
  # rows of the other seasons get theirs from SeasonRows.
  #
  module PairStatus
    # Display order.
    STATUSES = %i[pending missing upcoming in cancelled].freeze

    # Board states that mean something local waits.
    PENDING_STATES = %i[sql_pending prepare_failed needs_review ready_to_commit in_review results_ready structure_ready
                        manifest_pending].freeze

    module_function

    # Status of a board row (+row+: SeasonBoard::Row or Snapshot::Row: #state, #first_date).
    def for_board_row(row, today: Date.current)
      state = row.state&.to_sym
      return :cancelled if state == :cancelled
      return :in if state == :committed_with_results
      return :pending if PENDING_STATES.include?(state)

      row.first_date.present? && row.first_date > today ? :upcoming : :missing
    end
  end
end
