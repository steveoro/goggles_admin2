# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) The short federation badge of a row of a year pair, one colour per season type, both themes.
RSpec.describe SeasonBoard::FederationBadgeComponent, type: :component do
  def badge_for(code)
    render_inline(described_class.new(season_type_code: code))
    page.find('span.badge')
  end

  it 'labels FINA with its own colour', :aggregate_failures do
    badge = badge_for('MASFINA')
    expect(badge.text.strip).to eq('FINA')
    expect(badge['data-federation']).to eq('FINA')
    expect(badge[:class]).to include('bg-info-subtle')
  end

  it 'gives FIN, FINA, LEN, CSI and UISP a colour each' do
    classes = %w[MASFIN MASFINA MASLEN MASCSI MASUISP].map { |code| badge_for(code)[:class] }
    expect(classes.uniq.size).to eq(5)
  end

  it 'falls back to the season type code for another type', :aggregate_failures do
    badge = badge_for('XYZ')
    expect(badge.text.strip).to eq('XYZ')
    expect(badge[:class]).to include('bg-body-tertiary')
  end
end
