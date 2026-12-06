# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::RelayCategory do
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID,
                               begin_date: Date.new(2026, 10, 1), end_date: Date.new(2027, 9, 30))
  end
  let(:categories_cache) { PdfResults::CategoriesCache.new(season) }
  # The four members of a Calvino 2026 relay printed '80X' (ages 23, 20, 21, 32 at 2026: sum 96)
  let(:young_years) { [2003, 2006, 2005, 1994] }
  # A relay printed '120' at Calvino 2026 whose members sum 181 at 2026
  let(:older_years) { [1967, 1996, 1969, 1991] }

  before(:each) do
    FactoryBot.create(:category_type, season:, code: '000-999', age_begin: 1, age_end: 999, relay: true, undivided: true)
    [[60, 79], [80, 99], [100, 119], [120, 159], [160, 199], [200, 239]].each do |first, last|
      FactoryBot.create(:category_type, season:, code: "#{first}-#{last}", age_begin: first, age_end: last, relay: true)
    end
    FactoryBot.create(:category_type, season:, code: 'M80', age_begin: 80, age_end: 84)
  end

  def resolve(printed, years, meeting_date: '2026-11-01', legs: nil)
    described_class.resolve(source_category: printed, years_of_birth: years, meeting_date:, categories_cache:, legs:)
  end

  describe '.resolve' do
    it 'keeps a printed category of the season that fits the age sum' do
      expect(resolve('80-99', young_years)).to have_attributes(code: '80-99', source: 'printed', age_sum: 96, consistent: true,
                                                               computed_code: '80-99', printed: '80-99')
    end

    it 'keeps a printed category that contradicts the age sum, recording the mismatch' do
      resolution = resolve('120-159', older_years)

      expect(resolution).to have_attributes(code: '120-159', source: 'printed', age_sum: 181, consistent: false, computed_code: '160-199')
      expect(resolution).to be_inconsistent
    end

    it 'reads the printed shorthands as the band covering their number' do
      expect(['M120', '120', '80X', '100', 'M 80'].map { |text| resolve(text, []).code }).to eq(%w[120-159 120-159 80-99 100-119 80-99])
      expect(resolve('120 - 159', []).code).to eq('120-159')
    end

    it 'never takes an individual category of the same code for a relay' do
      expect(resolve('M80', []).code).to eq('80-99')
    end

    it 'takes the undivided category only when the source names it' do
      expect(resolve('000-999', young_years)).to have_attributes(code: '000-999', source: 'undivided', consistent: nil, age_sum: 96)
      expect(resolve('A', [])).to have_attributes(code: '000-999', source: 'undivided')
      expect(resolve('*', [])).to have_attributes(code: nil, source: 'unresolved')
    end

    it 'computes a real category code of the season from the age sum when nothing valid is printed' do
      expect(resolve(nil, young_years)).to have_attributes(code: '80-99', source: 'computed', age_sum: 96, consistent: nil, computed_code: '80-99')
      expect(resolve('N/A', older_years)).to have_attributes(code: '160-199', source: 'computed', printed: 'N/A')
    end

    it 'is unresolved without a printed category and without a year for every member' do
      expect(resolve(nil, [2003, 2006, nil, 1994])).to have_attributes(code: nil, source: 'unresolved', age_sum: nil, computed_code: nil)
      expect(resolve('', young_years.first(3))).to have_attributes(code: nil, source: 'unresolved')
      expect(resolve(nil, [])).not_to be_resolved
    end

    it 'sums every member of a relay with more legs' do
      years = [2004, 1998, 1995, 1989, 1980, 1976] # 6x50 at 2026-11-22: 22+28+31+37+46+50 = 214

      expect(resolve(nil, years, meeting_date: '2026-11-22', legs: 6)).to have_attributes(code: '200-239', age_sum: 214)
      expect(resolve(nil, years.first(4), meeting_date: '2026-11-22', legs: 6)).to have_attributes(code: nil, source: 'unresolved')
    end

    it 'is unresolved when no band covers the age sum' do
      expect(resolve(nil, [1940, 1941, 1942, 1943])).to have_attributes(code: nil, source: 'unresolved', age_sum: 338, computed_code: nil)
    end

    it 'takes the ages at the year of the meeting, also in the second year of the season' do
      expect(resolve(nil, young_years, meeting_date: Date.new(2027, 1, 10)).age_sum).to eq(100)
      expect(resolve(nil, young_years, meeting_date: '2027-01-10').code).to eq('100-119')
    end

    context 'without a categories cache' do
      let(:categories_cache) { nil }

      it 'keeps the printed text unchecked and computes nothing' do
        expect(resolve('M120', young_years)).to have_attributes(code: 'M120', source: 'printed', consistent: nil, computed_code: nil)
        expect(resolve(nil, young_years)).to have_attributes(code: nil, source: 'unresolved', age_sum: 96)
      end
    end
  end

  describe '.code_for' do
    it 'returns the code and whether it is the undivided one' do
      expect(described_class.code_for('100-119', categories_cache)).to eq(['100-119', false])
      expect(described_class.code_for('ASSOLUTI', categories_cache)).to eq(['000-999', true])
      expect(described_class.code_for('X171', categories_cache)).to be_nil
      expect(described_class.code_for(nil, categories_cache)).to be_nil
    end
  end

  describe '.age_reference_year' do
    it 'is the year of the meeting (AGE_REFERENCE :meeting_year)' do
      expect(described_class::AGE_REFERENCE).to eq(:meeting_year)
      expect(described_class.age_reference_year(meeting_date: '2026-11-01', season:)).to eq(2026)
      expect(described_class.age_reference_year(meeting_date: 'not a date')).to be_nil
    end
  end

  describe '.legs_of' do
    it 'reads the legs of the event, 4 by default' do
      expect(described_class.legs_of({ 'eventCode' => '6X50SL', 'eventLength' => '6x50' })).to eq(6)
      expect(described_class.legs_of({ 'eventCode' => 'S4X100MI' })).to eq(4)
      expect(described_class.legs_of({})).to eq(4)
    end
  end
end
