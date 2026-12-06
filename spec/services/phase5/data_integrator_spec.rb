# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Phase5::DataIntegrator, type: :service do
  # A non-FIN season type, so that the YOB fallback ages swimmers at the meeting year.
  # (FIN Master seasons use the season's end year instead - see the 2026-27 context below -
  # and the bare :season factory picks a random season type.)
  let(:season) { FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_CSI_ID) }

  let(:source_data) { { 'dates' => '2023-01-29' } }
  let(:phase3_data) do
    {
      'data' => {
        'swimmers' => [
          {
            'key' => 'F|PARALUPPI|ANNA|2002|CLOROMANIA SSD - MANTOVA',
            'gender_type_code' => 'F',
            'category_type_code' => 'U25'
          },
          { 'key' => 'M|ROSSI|MARIO|1970|Team A', 'gender_type_code' => 'M', 'category_type_code' => 'M50' },
          { 'key' => '|ROSSI|MARIO|1970|Team B', 'gender_type_code' => 'F', 'category_type_code' => 'M45' }
        ]
      }
    }
  end
  let(:integrator) do
    described_class.new(
      source_data: source_data,
      phase3_data: phase3_data,
      season: season,
      categories_cache: PdfResults::CategoriesCache.new(season)
    )
  end

  before(:each) do
    # Individual categories: U25 (under 25) + M25..M30 brackets
    FactoryBot.create(:category_type, season: season, code: 'U25', age_begin: 16, age_end: 24)
    FactoryBot.create(:category_type, season: season, code: 'M25', age_begin: 25, age_end: 29)
    FactoryBot.create(:category_type, season: season, code: 'M30', age_begin: 30, age_end: 34)
    # Relay categories: catch-all + real age-sum ranges
    FactoryBot.create(:category_type, season: season, code: '000-999', age_begin: 1, age_end: 999, relay: true, undivided: true)
    FactoryBot.create(:category_type, season: season, code: '100-119', age_begin: 100, age_end: 119, relay: true)
    FactoryBot.create(:category_type, season: season, code: '200-239', age_begin: 200, age_end: 239, relay: true)
  end

  describe '#integrate_individual_result' do
    let(:event) { { 'eventCode' => '50SL', 'eventGender' => 'F', 'relay' => false } }

    it 'keeps a source category that exists for the season' do
      result = { 'category' => 'M25', 'gender' => 'F', 'swimmer' => 'F|PARALUPPI|ANNA|2002|TEAM X' }
      expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('M25')
    end

    it 'resolves an invalid source category through the Phase-3 swimmer category' do
      result = { 'category' => 'A20', 'gender' => 'F',
                 'swimmer' => 'F|PARALUPPI|ANNA|2002|CLOROMANIA SSD - MANTOVA' }
      expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('U25')
    end

    it 'resolves a non-DB source code (e.g., FICR "UNF") through Phase 3' do
      result = { 'category' => 'UNF', 'gender' => 'F',
                 'swimmer' => 'F|PARALUPPI|ANNA|2002|CLOROMANIA SSD - MANTOVA' }
      expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('U25')
    end

    it 'disambiguates same-named swimmers of different teams through the team token' do
      result = { 'category' => 'A20', 'swimmer' => 'ROSSI|MARIO|1970|Team B' }
      integrated = integrator.integrate_individual_result(result: result, event: event)
      expect(integrated[:category]).to eq('M45')
      expect(integrated[:gender]).to eq('F')
    end

    it 'uses the Phase-3 category also when the source category is missing' do
      result = { 'gender' => 'F', 'swimmer' => 'F|PARALUPPI|ANNA|2002|CLOROMANIA SSD - MANTOVA' }
      expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('U25')
    end

    it 'falls back to YOB computation when the swimmer is not in Phase 3' do
      result = { 'category' => 'A20', 'gender' => 'M', 'swimmer' => 'M|ROSSI|MARIO|1997|TEAM Y' }
      # age at 2023-01-29 = 26 -> M25
      expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('M25')
    end

    context 'with a 2026-27 FIN Master season' do
      let(:season) do
        FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID,
                                   begin_date: Date.new(2026, 10, 1), end_date: Date.new(2027, 9, 30))
      end
      let(:source_data) { { 'dates' => '2026-11-22' } }
      let(:phase3_data) { nil }

      before(:each) do
        FactoryBot.create(:category_type, season:, code: 'M60', age_begin: 60, age_end: 64)
      end

      it 'uses the season reference year when an invalid category falls back to YOB' do
        result = { 'category' => 'UNF', 'gender' => 'M', 'swimmer' => 'M|RICCHI|MATTEO|1967|TEAM' }

        expect(integrator.integrate_individual_result(result:, event:)[:category]).to eq('M60')
      end
    end

    it 'keeps the raw source value when nothing can resolve it' do
      result = { 'category' => 'BOGUS', 'gender' => 'M', 'swimmer' => 'M||0|TEAM Y' }
      expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('BOGUS')
    end

    context 'without a season (no categories cache)' do
      let(:integrator) { described_class.new(source_data: source_data, phase3_data: phase3_data, season: nil) }

      it 'passes the source category through unchanged' do
        result = { 'category' => 'A20', 'gender' => 'F', 'swimmer' => 'F|PARALUPPI|ANNA|2002|TEAM' }
        expect(integrator.integrate_individual_result(result: result, event: event)[:category]).to eq('A20')
      end
    end
  end

  describe 'gender-less source keys ("|LAST|FIRST|YEAR|TEAM", as the PDF extraction writes them)' do
    let(:event) { { 'eventCode' => '50SL', 'eventGender' => '', 'relay' => false } }

    it 'takes the gender and the category resolved in Phase 3 (operator choice, or a key rebuilt with a gender)' do
      chosen = integrator.integrate_individual_result(result: { 'swimmer' => '|ROSSI|MARIO|1970|Team B' }, event: event)
      rebuilt = integrator.integrate_individual_result(result: { 'swimmer' => '|ROSSI|MARIO|1970|Team A' }, event: event)
      category = integrator.integrate_individual_result(result: { 'swimmer' => '|PARALUPPI|ANNA|2002|CLOROMANIA SSD - MANTOVA' }, event: event)
      expect([chosen[:gender], rebuilt[:gender]]).to eq(%w[F M])
      expect(category).to include(gender: 'F', category: 'U25')
    end

    it 'keeps the gender unknown when Phase 3 has none' do
      result = integrator.integrate_individual_result(result: { 'swimmer' => '|NOBODY|PAT|1990|Team Z' }, event: event)
      expect(result[:gender]).to be_blank
    end

    it 'reads the years of birth of gender-less relay members' do
      relay_event = { 'eventCode' => 'S4X50SL', 'eventGender' => 'M', 'relay' => true }
      members = %w[ROSSI BIANCHI VERDI NERI].map { |last| { 'swimmer' => "|#{last}|X|1970|TEAM X" } }
      result = { 'category' => '*', 'gender' => 'M', 'team' => 'TEAM X', 'laps' => members }
      # 4 x 53 at 2023 = 212
      expect(integrator.integrate_relay_result(result: result, event: relay_event)[:category]).to eq('200-239')
    end
  end

  describe '#find_swimmer_in_phase3' do
    let(:anna) { phase3_data['data']['swimmers'].first }

    it 'matches the exact phase-3 key' do
      expect(integrator.send(:find_swimmer_in_phase3, anna['key'])).to eq(anna)
    end

    it 'matches a partial key without gender prefix and team token' do
      expect(integrator.send(:find_swimmer_in_phase3, 'PARALUPPI|ANNA|2002')).to eq(anna)
      expect(integrator.send(:find_swimmer_in_phase3, '|PARALUPPI|ANNA|2002')).to eq(anna)
    end

    it 'matches a partial key carrying a different gender prefix' do
      expect(integrator.send(:find_swimmer_in_phase3, 'M|PARALUPPI|ANNA|2002')).to eq(anna)
    end

    it 'prefers the most complete match when two swimmers share name and YOB' do
      team_a, team_b = phase3_data['data']['swimmers'].last(2)
      expect(integrator.send(:find_swimmer_in_phase3, 'ROSSI|MARIO|1970|Team B')).to eq(team_b)
      expect(integrator.send(:find_swimmer_in_phase3, 'F|ROSSI|MARIO|1970|Team A')).to eq(team_a)
      expect(integrator.send(:find_swimmer_in_phase3, '|ROSSI|MARIO|1970|Team A')).to eq(team_a)
    end

    it 'falls back to the first name/YOB match when the team is missing or unknown' do
      team_a = phase3_data['data']['swimmers'][1]
      expect(integrator.send(:find_swimmer_in_phase3, 'ROSSI|MARIO|1970')).to eq(team_a)
      expect(integrator.send(:find_swimmer_in_phase3, 'ROSSI|MARIO|1970|Team C')).to eq(team_a)
    end

    it 'does not strip a last name starting with M or F as if it were a gender prefix' do
      expect(integrator.send(:find_swimmer_in_phase3, 'MARIO|ROSSI|1970')).to be_nil
    end

    it 'returns nil for unknown or blank keys' do
      expect(integrator.send(:find_swimmer_in_phase3, 'BIANCHI|LUCA|1980')).to be_nil
      expect(integrator.send(:find_swimmer_in_phase3, '')).to be_nil
    end

    it 'builds the swimmer indexes only once' do
      swimmers = phase3_data['data']['swimmers']
      allow(swimmers).to receive(:each_with_object).and_call_original
      3.times { integrator.send(:find_swimmer_in_phase3, 'PARALUPPI|ANNA|2002') }
      expect(swimmers).to have_received(:each_with_object).twice
    end
  end

  describe '#integrate_relay_result' do
    let(:event) { { 'eventCode' => '4X50SL', 'eventGender' => 'M', 'relay' => true } }
    let(:members) do
      %w[ROSSI BIANCHI VERDI NERI].map { |last| { 'swimmer' => "M|#{last}|MARIO|1970|TEAM X" } } # 4 x 53 at 2023 = 212
    end

    def integrate(result, on: event, **program)
      integrator.integrate_relay_result(result:, event: on, **program)
    end

    it 'keeps a valid relay age-range category' do
      result = { 'category' => '100-119', 'gender' => 'M', 'team' => 'TEAM X' }
      expect(integrate(result)).to include(category: '100-119', gender: 'M', missing_data: [])
      expect(integrate(result)[:relay_category]).to have_attributes(source: 'printed', consistent: nil)
    end

    it 'computes a real category code of the season from the swimmer ages' do
      result = { 'category' => '*', 'gender' => 'M', 'team' => 'TEAM X', 'laps' => members }
      expect(integrate(result)[:category]).to eq('200-239')
    end

    it 'takes the undivided category only when the source names it' do
      expect(integrate({ 'category' => 'A', 'gender' => 'M', 'team' => 'TEAM X' })[:category]).to eq('000-999')
    end

    it 'leaves an unresolved relay without a category (it must not be staged) and lists it' do
      integrated = integrate({ 'category' => '*', 'gender' => 'M', 'team' => 'TEAM X', 'timing' => "1'50.00" }, session_order: 2, event_code: 'S4X50SL')

      expect(integrated).to include(category: nil, gender: 'M', missing_data: ['relay_category'])
      expect(integrator.relay_categories_report).to include(unresolved: 1, not_staged: 1, printed: 0)
      expect(integrator.relay_categories_report[:unresolved_relays]).to eq(
        [{ program_key: '2-S4X50SL-?-M', team: 'TEAM X', relay_name: nil, timing: "1'50.00", printed: '*', age_sum: nil, computed: nil,
           reason: 'category' }]
      )
    end

    it 'keeps a printed category contradicting the ages, and lists it as inconsistent' do
      integrate({ 'category' => '100-119', 'gender' => 'M', 'team' => 'TEAM X', 'relay_name' => 'TEAM X A', 'laps' => members },
                session_order: 1, event_code: 'S4X50SL')

      report = integrator.relay_categories_report
      expect(report).to include(printed: 1, inconsistent: 1, not_staged: 0)
      expect(report[:inconsistent_relays].first).to include(program_key: '1-S4X50SL-100-119-M', relay_name: 'TEAM X A', printed: '100-119',
                                                            age_sum: 212, computed: '200-239')
    end

    it 'takes the gender from a complete relay of one gender, else the event, and never stages a relay without one' do
      genderless = members.map { |lap| { 'swimmer' => lap['swimmer'].sub(/\AM\|/, '|') } }
      female = members.map { |lap| { 'swimmer' => lap['swimmer'].sub(/\AM\|/, 'F|') } }

      expect(integrate({ 'category' => '100-119', 'laps' => female }, on: event.merge('eventGender' => nil))).to include(gender: 'F')
      expect(integrate({ 'category' => '100-119', 'laps' => genderless })).to include(gender: 'M', category: '100-119')
      unknown = integrate({ 'category' => '100-119', 'laps' => genderless }, on: { 'relay' => true })
      expect(unknown).to include(gender: nil, category: nil, missing_data: ['relay_gender'])
      expect(integrator.relay_categories_report).to include(gender_unresolved: 1, not_staged: 1)
      expect(integrator.relay_categories_report[:unresolved_relays].first).to include(reason: 'gender', program_key: '?-?-100-119-?')
    end
  end
end
