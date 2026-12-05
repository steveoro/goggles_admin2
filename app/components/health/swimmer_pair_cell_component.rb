# frozen_string_literal: true

module Health
  #
  # = Health::SwimmerPairCellComponent
  #
  # Title cell of a 'swimmers.possible_duplicates' row in the findings grid (HealthFindingsGrid): the finding link, then
  # a collapsed <details> whose summary shows the verdict chip and "Compare badges"; opening it shows the side-by-side
  # table in a full-width row below (expand_row_controller.js; inside the cell without JS), loaded on first show (lazy
  # Turbo frame of Health::FindingsController#comparison, compact). Nothing is loaded while it stays closed.
  #
  class SwimmerPairCellComponent < ViewComponent::Base
    def initialize(finding:)
      super()
      @finding = finding
    end

    protected

    attr_reader :finding

    def verdict = finding.payload.is_a?(Hash) ? finding.payload['verdict'] : nil
    def frame_id = "health-finding-#{finding.id}-comparison"
  end
end
