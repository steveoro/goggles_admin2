# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::CatchUpButtonComponent
  #
  # (0.20.53) The board's "Prepare all" button of the year pair shown (wrapper +#season-board-prepare-all+, also the
  # target of the automation switch's turbo stream): it posts the pair's year to SeasonBoard::CatchUpsController.
  # On the current pair it runs today's planner pass while auto_prepare is on; on any pair it queues the catch-up of
  # the pair's other seasons (SeasonBoard::CatchUp) when their plan holds work (its counts on the button). Disabled,
  # with the reason as its title: no ops DB, a pass of the pair already queued, nothing to do, or only the staging
  # left while the board season has sources in progress.
  #
  class CatchUpButtonComponent < ViewComponent::Base
    # - plan: the SeasonBoard::CatchUp::Plan of the pair's other seasons (nil: none to read);
    # - pass_queued: SeasonBoard::CatchUp::State.queued?(year); auto_prepare: the switch; ops_available: Ops.available?.
    def initialize(year:, current_pair:, plan:, pass_queued:, auto_prepare:, ops_available:) # rubocop:disable Metrics/ParameterLists
      super()
      @year = year
      @current_pair = current_pair
      @plan = plan
      @pass_queued = pass_queued
      @auto_prepare = auto_prepare
      @ops_available = ops_available
    end

    # The button of the pair of +year+, reading the switches and the pass state; +plan+ built when :build (the turbo
    # stream of the automation switch), else as given (the board page: nil when unreadable).
    def self.for_pair(year:, board_season: Builder.latest_season, plan: :build)
      seasons = YearPairs.seasons(year)
      ops = Ops.available?
      plan = build_plan(seasons - [board_season], board_season, ops) if plan == :build
      new(year:, current_pair: seasons.include?(board_season), plan:, pass_queued: CatchUp::State.queued?(year),
          auto_prepare: DataFix::Automation.enabled?(:auto_prepare), ops_available: ops)
    end

    # The plan of the pair's other seasons (nil without the ops DB), with the stored board counts: never a board build.
    def self.build_plan(seasons, board_season, ops)
      ops ? CatchUp.new(seasons:, board_season:, board_counts: CatchUp.stored_board_counts(board_season)).plan : nil
    end

    attr_reader :year

    def enabled? = disabled_reason.nil?

    # Why the button is disabled (Symbol), or nil.
    def disabled_reason
      return :ops_unavailable unless @ops_available
      return nil if planner_pass?
      return :pass_queued if @pass_queued
      return nil if @plan&.queued?
      return :turn_waits if turn_waits?

      staging_waits? ? :staging_waits : :nothing_to_do
    end

    # "N to prepare · M PDFs to read · 1 to stage" (the plan's work), or nil.
    def counts_text
      return nil unless @plan&.queued?

      parts = []
      parts << t('season_board.catch_up.counts.to_prepare', count: @plan.prepares.size) if @plan.prepares.any?
      parts << t('season_board.catch_up.counts.pdfs', count: @plan.pdfs.size) if @plan.pdfs.any?
      parts << t('season_board.catch_up.counts.staging') if @plan.next_up
      parts.join(' · ')
    end

    def title
      reason = disabled_reason
      return t('season_board.catch_up.disabled.turn_waits', date: @plan.holder.date || '–', name: @plan.holder.name) if reason == :turn_waits
      return t("season_board.catch_up.disabled.#{reason}", count: @plan&.staging_wait.to_i) if reason

      t(@current_pair ? 'season_board.catch_up.tooltip_current' : 'season_board.catch_up.tooltip')
    end

    def action_path = Rails.application.routes.url_helpers.season_board_catch_up_path

    private

    # Today's rule of the current pair: the planner pass of the board season.
    def planner_pass? = @current_pair && @auto_prepare

    # The source whose turn it is holds the staging (its commit, its run or a failure to fix first): it holds Phase 5,
    # or nothing else waits (no board row in progress).
    def turn_waits? = @plan&.holder.present? && (@plan.holder_staged || @plan.staging_wait.zero?)

    # Only sources ready up to step 4 are left, and the board season has sources in progress.
    def staging_waits? = @plan.present? && @plan.staging_wait.positive? && (@plan.counts[:awaiting_turn].to_i.positive? || @plan.holder.present?)
  end
end
