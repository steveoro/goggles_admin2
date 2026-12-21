# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::SeasonRow
  #
  # (0.20.48) A row of a season of a year pair other than the board's FIN season (SeasonRows):
  # - kind: :calendar (a calendar row), :meeting (a meeting no calendar row links), :season (a FINA / LEN season without
  #   a meeting in the DB) or :source (a source waiting in results.new tied to no row);
  # - key: "<season id>-c<calendar id>", "-m<meeting id>", "-s" or "-src-<base>" (also the DOM id);
  # - status: one of PairStatus::STATUSES; detail (pending rows only): :waiting (not prepared yet), :preparing,
  #   :prepare_failed, :needs_review, :ready_to_commit, :in_review (phase files, no pipeline record: a session opened by
  #   hand) or :sql_pending (a commit SQL waiting to be pushed, no source);
  # - source_path / review_phase: the waiting source tied to the row and the Data-Fix step to open;
  # - tied_to (:source rows only, 0.20.49): the name of the row the file is tied to when that row already shows another
  #   file (a second file of the row), nil for a file tied to no row.
  #
  SeasonRow = Data.define(:season_id, :season_type_code, :kind, :key, :date, :name, :place, :calendar_id, :meeting_id,
                          :mir_count, :mrr_count, :status, :detail, :source_path, :review_phase, :tied_to) do
    def initialize(place: nil, calendar_id: nil, meeting_id: nil, mir_count: 0, mrr_count: 0, detail: nil, # rubocop:disable Metrics/ParameterLists
                   source_path: nil, review_phase: nil, tied_to: nil, **)
      super
    end

    def results_count = mir_count.to_i + mrr_count.to_i

    def pending? = status == :pending

    # True when the tied source can be prepared from the board (never prepared, or its prepare failed).
    def preparable? = source_path.present? && %i[waiting prepare_failed].include?(detail)
  end
end
