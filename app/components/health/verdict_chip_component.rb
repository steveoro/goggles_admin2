# frozen_string_literal: true

module Health
  #
  # = Health::VerdictChipComponent
  #
  # Chip of a 'swimmers.possible_duplicates' verdict (Health::SwimmerPairComparison::VERDICTS): what the badges say
  # about the pair, with the reading as tooltip. Green: likely the same person; yellow: check the timeline; grey / red:
  # likely two people with the same name. Renders nothing for a blank verdict (findings stored before 0.10.112).
  #
  # == Usage
  #   = render(Health::VerdictChipComponent.new(verdict: finding.payload['verdict']))
  #
  class VerdictChipComponent < ViewComponent::Base
    CSS = {
      'same_person' => 'text-bg-success', 'same_results' => 'text-bg-success',
      'same_team_other_seasons' => 'text-bg-warning',
      'different_teams' => 'bg-secondary-subtle text-secondary-emphasis border',
      'different_people' => 'bg-danger-subtle text-danger-emphasis border',
      'unclear' => 'bg-body-secondary text-body-secondary border'
    }.freeze
    ICONS = {
      'same_person' => 'fa-user-check', 'same_results' => 'fa-clone', 'same_team_other_seasons' => 'fa-user-clock',
      'different_teams' => 'fa-people-arrows', 'different_people' => 'fa-user-group', 'unclear' => 'fa-circle-question'
    }.freeze

    # The verdict label (also used by the grid filter).
    def self.label(verdict) = I18n.t("health.swimmer_comparison.verdicts.#{verdict}.label", default: verdict.to_s)

    def initialize(verdict:)
      super()
      @verdict = verdict.to_s
    end

    def render? = @verdict.present?

    def call
      hint = t("health.swimmer_comparison.verdicts.#{@verdict}.hint", default: '')
      content_tag(:span, class: "badge #{CSS.fetch(@verdict, 'text-bg-secondary')} health-verdict", title: hint.presence,
                         data: { swimmer_verdict: @verdict }) do
        safe_join([content_tag(:i, '', class: "fa-solid #{ICONS.fetch(@verdict, 'fa-circle-question')} me-1", 'aria-hidden' => 'true'),
                   self.class.label(@verdict)])
      end
    end
  end
end
