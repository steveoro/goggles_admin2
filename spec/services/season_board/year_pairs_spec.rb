# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) A year pair: the seasons of one championship year (GogglesDb::Season::CHAMPIONSHIP_YEAR_SQL, kept as it is).
RSpec.describe SeasonBoard::YearPairs, type: :service do
  def season_of(code, from, to)
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date: Date.parse(from), end_date: Date.parse(to))
  end

  let!(:fina) { season_of('MASFINA', '2031-06-26', '2031-07-05') }
  let!(:fin) { season_of('MASFIN', '2031-10-01', '2032-09-30') }
  let!(:len) { season_of('MASLEN', '2032-02-23', '2032-03-03') }

  it 'counts a June-August start in the year it ends, a January-May start in the year before', :aggregate_failures do
    expect(described_class.year_of(fina)).to eq(2031)
    expect(described_class.year_of(fin)).to eq(2031)
    expect(described_class.year_of(len)).to eq(2031)
  end

  it 'lists the seasons of a pair by start date, whatever their federation' do
    expect(described_class.seasons(2031)).to eq([fina, fin, len])
  end

  it 'lists the year among every pair, newest first', :aggregate_failures do
    expect(described_class.years).to include(2031)
    expect(described_class.years).to eq(described_class.years.sort.reverse)
  end

  it 'labels a pair with both years' do
    expect(described_class.label(2026)).to eq('2026/2027')
  end

  it 'names the federation of a season type', :aggregate_failures do
    expect(described_class.federation('MASFINA')).to eq('FINA')
    expect(described_class.federation('MASLEN')).to eq('LEN')
    expect(described_class.federation('MASFIN')).to eq('FIN')
    expect(described_class.federation('XYZ')).to eq('XYZ')
  end

  it 'tells a FINA or LEN championship from a circuit season', :aggregate_failures do
    expect(described_class.championship?(fina)).to be(true)
    expect(described_class.championship?(len)).to be(true)
    expect(described_class.championship?(fin)).to be(false)
  end

  it 'gives the current pair as the year of the latest FIN season' do
    expect(described_class.current_year).to eq(described_class.year_of(SeasonBoard::Builder.latest_season))
  end
end
