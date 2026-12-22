# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::CatchUpsController
  #
  # (0.20.53) The board's "Prepare all" button, scoped to the year pair shown (param +year+): it queues the catch-up
  # pass of the pair's seasons other than the board's FIN season (SeasonBoardCatchUpJob, when their plan holds work and
  # no pass of the pair is queued) and, on the current pair, today's planner pass of the board season
  # (PipelinePlannerJob, while auto_prepare is on). Back to the same pair. Nothing here commits or pushes.
  #
  class CatchUpsController < ApplicationController
    # [POST] /season_board/catch_up (year)
    def create
      year = params[:year].to_i
      return redirect_to(season_board_path) unless YearPairs.years.include?(year)
      return answer(year, :warning, :ops_unavailable) unless Ops.available?

      seasons = YearPairs.seasons(year)
      planner = queue_planner(seasons.include?(board_season))
      return answer(year, :warning, :pass_queued) if planner.nil? && CatchUp::State.queued?(year)

      answer(year, *outcome(planner, queue_catch_up(year, seasons)))
    rescue StandardError => e
      Rails.logger.error("[SeasonBoard::CatchUpsController] pass of #{year} not queued: #{e.class}: #{e.message}")
      answer(year, :error, :failed, error: e.message)
    end

    private

    def board_season = @board_season ||= Builder.latest_season

    # Today's planner pass on the current pair (auto_prepare on): the job, or nil.
    def queue_planner(current_pair)
      return nil unless current_pair && DataFix::Automation.enabled?(:auto_prepare)

      PipelinePlannerJob.perform_later(trigger: 'board')
    end

    # The catch-up pass of the pair's other seasons, when their plan holds work and none is queued: the job, or nil.
    def queue_catch_up(year, seasons)
      return nil if CatchUp::State.queued?(year)

      board_counts = CatchUp.stored_board_counts(board_season)
      return nil unless CatchUp.new(seasons: seasons - [board_season], board_season:, board_counts:).plan.queued?

      CatchUp::State.queue!(year)
      SeasonBoardCatchUpJob.perform_later(year:)
    end

    def outcome(planner, catch_up)
      return %i[info queued] if catch_up
      return %i[info planner_queued] if planner

      %i[warning nothing_to_do]
    end

    def answer(year, level, key, **values)
      flash[level] = I18n.t("season_board.catch_up.flash.#{key}", **values)
      redirect_to(season_board_path(year:))
    end
  end
end
