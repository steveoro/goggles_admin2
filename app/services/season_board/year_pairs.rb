# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::YearPairs
  #
  # (0.20.48) The year pairs of the Season board: a pair "2026/2027" holds the seasons whose championship year is 2026
  # (GogglesDb::Season::CHAMPIONSHIP_YEAR_SQL, the rule of the GoggleCup, the best-result views and goggles_db_base_year(),
  # kept as it is by the operator on 2026-12-21: a season starting September-December counts in its start year,
  # June-August in its end year, January-May in the year before). Typically one FIN season, at most one FINA and one
  # LEN. The current pair is the one of the board's FIN season (Builder.latest_season).
  #
  module YearPairs
    # Season types of the international championships (one event a season, no calendar).
    CHAMPIONSHIP_CODES = %w[MASFINA MASLEN].freeze

    module_function

    # Championship year (Integer) of +season+, or nil without one.
    def year_of(season)
      return if season.nil?

      GogglesDb::Season.unscoped.where(id: season.id).pick(GogglesDb::Season::CHAMPIONSHIP_YEAR_SQL)&.to_i
    end

    # Championship year of the board's FIN season, or nil without one.
    def current_year = year_of(Builder.latest_season)

    # Every championship year holding a season (Integers), newest first.
    def years
      GogglesDb::Season.unscoped.distinct.pluck(GogglesDb::Season::CHAMPIONSHIP_YEAR_SQL).compact.map(&:to_i).sort.reverse
    end

    # The seasons of the pair +year+, by start date (then id).
    def seasons(year) = GogglesDb::Season.for_championship_year(year).reorder(:begin_date, :id).to_a

    # "2026/2027" for 2026.
    def label(year) = "#{year}/#{year.to_i + 1}"

    # True for a FINA or LEN season.
    def championship?(season) = CHAMPIONSHIP_CODES.include?(season&.season_type&.code)

    # Short federation name of a season type code: "MASFINA" => "FINA"; a code without the prefix as it is.
    def federation(code) = code.to_s.delete_prefix('MAS')
  end
end
