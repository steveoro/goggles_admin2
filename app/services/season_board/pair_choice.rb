# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PairChoice
  #
  # (0.20.48) The year pair the Season board shows: the 'year' request param when a season has that championship year
  # (then remembered in the ops setting 'season_board.year'), else the remembered one while a season still has it, else
  # the current pair (YearPairs.current_year). Without the ops DB nothing is remembered. As Sources::SeasonSelection.
  # The live refresh of the page (frame=1) passes the year of the page and stores nothing (store: false).
  #
  module PairChoice
    SETTING_KEY = 'season_board.year'

    module_function

    # The championship year (Integer) to show, storing a valid +param+ as the new choice (unless +store+ is false); nil
    # without any season.
    def call(param, store: true)
      requested = valid_year(param)
      if requested
        Ops.safely { Ops::Setting.store!(SETTING_KEY, requested) if Ops.available? } if store
        return requested
      end

      valid_year(stored) || YearPairs.current_year
    end

    # The remembered year, or nil.
    def stored = Ops.safely { Ops.available? ? Ops::Setting.fetch(SETTING_KEY) : nil }

    # +value+ as an Integer when a season has that championship year, else nil.
    def valid_year(value)
      year = value.to_s.strip
      return unless year.match?(/\A\d{4}\z/)

      YearPairs.years.include?(year.to_i) ? year.to_i : nil
    end
  end
end
