# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::FederationBadgeComponent
  #
  # (0.20.48) The short federation badge of a row of a year pair ("FIN", "FINA", "LEN", "CSI", "UISP": the season type
  # code without its "MAS" prefix), one colour per federation from the theme-aware Bootstrap "subtle" utilities.
  #
  class FederationBadgeComponent < ViewComponent::Base
    # Federation => Bootstrap colour name.
    COLOURS = { 'FIN' => 'primary', 'FINA' => 'info', 'LEN' => 'success', 'CSI' => 'warning', 'UISP' => 'secondary' }.freeze
    OTHER_CSS = 'bg-body-tertiary text-body-emphasis border'

    def initialize(season_type_code:)
      super()
      @label = YearPairs.federation(season_type_code)
    end

    attr_reader :label

    def css
      colour = COLOURS[@label]
      colour ? "bg-#{colour}-subtle text-#{colour}-emphasis border border-#{colour}-subtle" : OTHER_CSS
    end
  end
end
