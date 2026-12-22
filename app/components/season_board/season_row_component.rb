# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::SeasonRowComponent
  #
  # (0.20.48) A row (SeasonRow) of a season of a year pair other than the board's FIN season, in the board table's seven
  # columns: date, federation badge + name, place, local meeting, status (+ the pipeline detail of a waiting source),
  # activity (none: nothing automatic acts on these rows) and the operator's actions on a waiting source: "Prepare" (the
  # Sources prepare, which returns to the board) when it was never prepared or its prepare failed, "Commit" (0.20.53)
  # when it is ready to commit, "Open in Data-Fix".
  #
  class SeasonRowComponent < ViewComponent::Base
    STATUS_CSS = {
      pending: 'text-bg-warning',
      missing: 'bg-danger-subtle text-danger-emphasis border border-danger-subtle',
      upcoming: 'bg-info-subtle text-info-emphasis border border-info-subtle',
      in: 'text-bg-success',
      cancelled: 'text-bg-secondary'
    }.freeze

    def initialize(row:, csrf_token: nil)
      super()
      @row = row
      @csrf_token = csrf_token
    end

    attr_reader :row, :csrf_token

    def dom_id = "season-row-#{row.key.to_s.parameterize}"

    def status_css = STATUS_CSS.fetch(row.status, 'text-bg-secondary')

    # Second line of the name cell for a season row or a source tied to no row.
    def kind_note
      case row.kind
      when :season then t('season_board.season_rows.no_meeting')
      when :source then row.tied_to ? t('season_board.season_rows.second_source', name: row.tied_to) : t('season_board.season_rows.source')
      end
    end

    def actions? = row.pending? && row.source_path.present?

    def prepare_path = Rails.application.routes.url_helpers.sources_prepare_path

    def open_path = ActionPaths.review_step_path(row.source_path, row.review_phase || 1)

    # (0.20.53) the commit summary of a source ready to commit (commit oldest first: the catch-up stages one at a time).
    def commit? = row.detail == :ready_to_commit

    def commit_path = Rails.application.routes.url_helpers.data_fix_commit_summary_path(file_path: row.source_path)
  end
end
