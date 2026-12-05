# frozen_string_literal: true

module Health
  #
  # = Health::SwimmerComparisonComponent
  #
  # Side-by-side badges of a possible swimmer duplicate pair (a Health::SwimmerPairComparison::Result), one row per season:
  # each swimmer's teams (name, id, city) with their result counts, the meetings both swam and the races both swam.
  # Rows (theme-aware tints): green = same team in the same season, yellow = different teams in the same season, red =
  # same race with different times. The verdict chip and its reason line head the table (the chip is left out in +compact+ mode, where
  # the grid row already shows it).
  #
  class SwimmerComparisonComponent < ViewComponent::Base
    # Seasons listed in the reason line.
    REASON_SEASONS = 6

    # == Params:
    # - result: Health::SwimmerPairComparison::Result, or nil when a swimmer no longer exists;
    # - compact: true inside a findings grid row.
    def initialize(result:, compact: false)
      super()
      @result = result
      @compact = compact
    end

    protected

    attr_reader :result, :compact

    def scope = 'health.swimmer_comparison'

    # The seasons behind the verdict (e.g. "Seasons: 2013/2014"), or the verdict reading when there are none.
    def reason
      seasons = result.verdict_seasons.map(&:header_year)
      return t("#{scope}.verdicts.#{result.verdict}.hint") if seasons.empty?

      list = seasons.first(REASON_SEASONS).join(', ')
      list += ', ...' if seasons.size > REASON_SEASONS
      t("#{scope}.verdict_seasons", seasons: list)
    end

    def window_text
      window = result.window
      text = t("#{scope}.window", from: window.oldest&.header_year, to: window.newest&.header_year, count: window.fin_seasons.size)
      text = "#{text} #{t("#{scope}.window_extra", season: window.extra_season.header_year)}" if window.extra_season
      "#{text} #{t("#{scope}.window_older")}"
    end

    # Theme-aware row tints (the .table-* variants keep their light colours in dark mode; see components/_tables.scss).
    def row_class(row)
      return 'bg-danger-subtle' if row.different_time_clashes.positive?

      { same_team: 'bg-success-subtle', different_teams: 'bg-warning-subtle' }[row.relation]
    end

    def other_type?(row) = row.season.type_code.present? && row.season.type_code != 'MASFIN'
  end
end
