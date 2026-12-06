# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::RelayPrograms do
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID, edition_type_id: GogglesDb::EditionType::YEARLY_ID,
                               timing_type_id: GogglesDb::TimingType::AUTOMATIC_ID)
  end
  let!(:band80) { FactoryBot.create(:category_type, season:, code: '80-99', age_begin: 80, age_end: 99, relay: true) }
  let!(:band120) { FactoryBot.create(:category_type, season:, code: '120-159', age_begin: 120, age_end: 159, relay: true) }
  let!(:individual_m80) { FactoryBot.create(:category_type, season:, code: 'M80', age_begin: 80, age_end: 84) }
  let(:relay_programs) { described_class.new(season_id: season.id, categories_cache: nil) }

  def program(category_code, gender_code = 'X', relay: true)
    { 'session_order' => 1, 'event_key' => 'M4X50SL', 'event_code' => 'M4X50SL', 'category_code' => category_code,
      'gender_code' => gender_code, 'relay' => relay }
  end

  describe '#category_type_for' do
    it 'resolves a relay category code of the season (cache built from the season when none is given)' do
      expect(relay_programs.category_type_for('120-159')).to have_attributes(id: band120.id, code: '120-159')
    end

    it 'reads the printed shorthands the way Phase 5 does' do
      expect(%w[M120 80X].map { |code| relay_programs.category_type_for(code)&.id }).to eq([band120.id, band80.id])
    end

    it 'never resolves a relay code to an individual category, nor guesses an unknown code' do
      expect(relay_programs.category_type_for(individual_m80.code)&.id).to eq(band80.id)
      expect(['M25', 'X171', 'N/A', '', nil].map { |code| relay_programs.category_type_for(code) }).to all(be_nil)
    end
  end

  describe '#preflight_errors' do
    it 'accepts relay programs with a relay category and a gender of the season, ignoring individual programs' do
      expect(relay_programs.preflight_errors([program('80-99', 'M'), program('120-159'), program('Z99', 'M', relay: false)])).to eq([])
    end

    it 'lists the relay programs without a relay category or a gender' do
      errors = relay_programs.preflight_errors([program('X171'), program('120-159', ''), program('80-99')])

      expect(errors.size).to eq(1)
      expect(errors.first).to include('2 relay program(s)', '1-M4X50SL-X171-X', '1-M4X50SL-120-159-', 'use the result PDF')
    end
  end

  describe 'Import::Committers::Main' do
    let(:tmp_dir) { Dir.mktmpdir }
    let(:src_path) { File.join(tmp_dir, 'relay-lt4.json').tap { |path| File.write(path, '{}') } }
    let(:committer) do
      Import::Committers::Main.new(source_path: src_path, **(1..5).to_h { |phase| [:"phase#{phase}_path", phase_path(phase)] })
    end

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    def phase_path(phase) = File.join(tmp_dir, "relay-lt4-phase#{phase}.json")

    def write_phase(phase, payload)
      File.write(phase_path(phase), JSON.generate(payload))
    end

    it 'resolves the category of a relay program to a relay category only' do
      committer.instance_variable_set(:@season_id, season.id)
      committer.instance_variable_set(:@categories_cache, PdfResults::CategoriesCache.new(season))

      expect(committer.send(:resolve_category_type, 'M80', is_relay: true)&.id).to eq(band80.id)
      expect(committer.send(:resolve_category_type, 'M80', is_relay: false)&.id).to eq(individual_m80.id)
      expect(committer.send(:resolve_category_type, 'X171', is_relay: true)).to be_nil
    end

    it 'refuses a relay program without a relay category before writing anything' do
      write_phase(1, { 'data' => { 'season_id' => season.id, 'name' => 'Relay Test' } })
      write_phase(5, { 'programs' => [program('X171'), program('80-99')] })
      allow(committer).to receive(:commit_phase1_entities)

      expect { committer.commit_all }.to raise_error(StandardError, /relay program\(s\) without a relay category.*1-M4X50SL-X171-X/)
      expect(committer).not_to have_received(:commit_phase1_entities)
      expect(committer.stats[:errors].first).to include('MeetingProgram preflight error (relay programs)')
      expect(committer.sql_log.last).to eq('ROLLBACK;')
    end
  end
end
