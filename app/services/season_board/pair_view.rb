# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PairView
  #
  # (0.20.48) The rows of a year pair as the Season board lists them: the rows of the board's FIN season (+board+, a
  # Builder::Result, given only for the current pair) in their own order, with the rows of the other seasons
  # (+season_rows+, SeasonRow) slotted in by date: each dated one right before the first board row starting after it,
  # the undated ones (a calendar row without a date, a source tied to no row) last. Every row has a status
  # (PairStatus: a board row through its state) for the pair's counts and status filter.
  #
  class PairView
    # One listed row: +kind+ :board (+row+ a board row) or :season (+row+ a SeasonRow).
    Entry = Data.define(:kind, :row, :status) do
      def board? = kind == :board
    end

    attr_reader :year, :board

    def initialize(year:, board: nil, season_rows: [], today: Date.current)
      @year = year
      @board = board
      @season_rows = season_rows
      @today = today
    end

    # True for the current pair (the board's FIN season is part of it).
    def current? = board.present?

    # Every Entry of the pair, in display order.
    def entries
      @entries ||= merge(board_entries, @season_rows.map { |row| Entry.new(kind: :season, row:, status: row.status) })
    end

    # Hash status => count of the pair's rows (PairStatus::STATUSES order, zero counts left out).
    def status_counts
      tally = entries.map(&:status).tally
      PairStatus::STATUSES.each_with_object({}) { |status, hash| hash[status] = tally[status] if tally[status] }
    end

    # The entries the +filters+ (Filters) show: a state chip keeps the board rows in that state only (ignored on a pair
    # without the board, which shows no state chip); a status chip every row of that status; otherwise the board rule
    # (unlinked and past done rows hidden unless toggled on) and the past rows of the other seasons already in hidden
    # unless "show done".
    def visible(filters)
      return entries.select { |entry| entry.board? && entry.row.state.to_s == filters.state } if filters.state && current?
      return entries.select { |entry| entry.status.to_s == filters.status } if filters.status

      entries.reject { |entry| hidden?(entry, filters) }
    end

    # Rows hidden as done unless "show done" (the count of its toggle).
    def done_count = entries.count { |entry| done?(entry) }

    private

    def board_entries
      return [] unless board

      board.rows.map { |row| Entry.new(kind: :board, row:, status: PairStatus.for_board_row(row, today: @today)) }
    end

    def merge(board_entries, season_entries)
      dated, undated = season_entries.partition { |entry| entry.row.date }
      queue = dated.sort_by { |entry| [entry.row.date, entry.row.key] }
      board_entries.each_with_object([]) do |entry, list|
        start = entry.row.first_date
        list << queue.shift while start && queue.any? && queue.first.row.date < start
        list << entry
      end + queue + undated
    end

    def hidden?(entry, filters)
      (done?(entry) && !filters.show_done) || (entry.board? && entry.row.state == :not_linked && !filters.show_unlinked)
    end

    # A past board row committed with results (Builder.hidden_as_done?), a past row of another season already in.
    def done?(entry)
      return Builder.hidden_as_done?(entry.row, today: @today) if entry.board?

      entry.status == :in && entry.row.date.present? && entry.row.date < @today
    end
  end
end
