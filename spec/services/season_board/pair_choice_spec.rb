# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) The year pair the Season board shows: the 'year' param when a season has that championship year (then
# remembered in the ops setting 'season_board.year'), else the remembered one, else the current pair.
RSpec.describe SeasonBoard::PairChoice, type: :service do
  before(:each) do
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code: 'MASFIN'),
                               begin_date: Date.new(2033, 10, 1), end_date: Date.new(2034, 9, 30))
    Ops::Setting.where(key: described_class::SETTING_KEY).delete_all
  end

  it 'stores and returns a year holding a season', :aggregate_failures do
    expect(described_class.call('2033')).to eq(2033)
    expect(Ops::Setting.fetch(described_class::SETTING_KEY)).to eq(2033)
    expect(described_class.call(nil)).to eq(2033)
  end

  it 'ignores a year with no season or a word, and returns the stored year', :aggregate_failures do
    described_class.call('2033')
    expect(described_class.call('1890')).to eq(2033)
    expect(described_class.call('abc')).to eq(2033)
  end

  it 'stores nothing when asked not to (the live refresh of the page)', :aggregate_failures do
    expect(described_class.call('2033', store: false)).to eq(2033)
    expect(Ops::Setting.fetch(described_class::SETTING_KEY)).to be_nil
  end

  it 'opens on the current pair without a stored choice' do
    expect(described_class.call(nil)).to eq(SeasonBoard::YearPairs.current_year)
  end

  it 'opens on the current pair without the ops DB' do
    allow(Ops).to receive(:available?).and_return(false)
    expect(described_class.call('2033')).to eq(2033)
    expect(described_class.call(nil)).to eq(SeasonBoard::YearPairs.current_year)
  end
end
