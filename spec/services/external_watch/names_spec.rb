# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExternalWatch::Names do
  it 'reads the edition as a number from an ordinal, a caret, a leading number or a Roman numeral' do
    {
      '25°Trofeo Master Città di Verolanuova' => 25, '1^Manifestazione Provinciale' => 1, '7 Trofeo Gonzaga' => 7,
      'XXI Meeting della Solidarieta\'' => 21, 'XVIII° Memorial Brunelleschi' => 18, 'II TrofeoMaster Sporting' => 2,
      'Coppa FIN Calabria - 1ª tappa' => 1, 'Campionato indoor open nuoto master - distanze speciali 1500mt' => nil,
      'Swimmicup Merry X-Master Ed.2026' => nil, 'Memorial Calvino - 2° ediz. Master' => 2
    }.each { |title, edition| expect([title, described_class.edition(title)]).to eq([title, edition]) }
  end

  it 'keeps the distinctive words only, accents and stop words out' do
    expect(described_class.words('17° TROFEO MASTER CITTA\' DI SARONNO 2026')).to eq(%w[saronno])
    expect(described_class.words('21° meeting della Solidarietà')).to eq(%w[solidarieta])
  end
end
