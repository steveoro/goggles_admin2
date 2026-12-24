# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Recompute::International do
  def season_of(code) = FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:))

  it 'gives FINA for a MASFINA season and LEN for a MASLEN one', :aggregate_failures do
    expect(described_class.federation_code(season_of('MASFINA'))).to eq('FINA')
    expect(described_class.federation_code(season_of('MASLEN'))).to eq('LEN')
  end

  it 'gives nil for a FIN, CSI or UISP season', :aggregate_failures do
    %w[MASFIN MASCSI MASUISP].each { |code| expect(described_class.federation_code(season_of(code))).to be_nil }
  end

  it 'accepts a season id, as an Integer or a String', :aggregate_failures do
    season = season_of('MASFINA')
    expect(described_class.federation_code(season.id)).to eq('FINA')
    expect(described_class.federation_code(season.id.to_s)).to eq('FINA')
  end

  it 'gives nil for nil and for an unknown id', :aggregate_failures do
    expect(described_class.federation_code(nil)).to be_nil
    expect(described_class.federation_code(0)).to be_nil
    expect(described_class.federation_code(GogglesDb::Season.maximum(:id).to_i + 1000)).to be_nil
  end

  it 'answers season? from the federation code', :aggregate_failures do
    expect(described_class.season?(season_of('MASLEN'))).to be(true)
    expect(described_class.season?(season_of('MASFIN'))).to be(false)
    expect(described_class.season?(nil)).to be(false)
  end

  it 'names the nations whose swimmers are imported' do
    expect(described_class::NATIONS).to eq(%w[ITA SMR])
  end

  it 'never gets a FINA or LEN season from the plain factory (spec/support/factory_season_types.rb)' do
    expect(Array.new(40) { FactoryBot.build(:season).season_type_id }).to all(be_between(1, 6))
  end
end
