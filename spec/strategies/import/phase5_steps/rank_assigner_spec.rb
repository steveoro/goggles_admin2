# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Phase5Steps::RankAssigner do
  describe '.source_rank' do
    it 'reads the first printed rank of an individual row (ranking, rank, position, pos)', :aggregate_failures do
      expect(described_class.source_rank({ 'ranking' => '2', 'rank' => '5' })).to eq([2, false])
      expect(described_class.source_rank({ 'position' => 4 })).to eq([4, false])
      expect(described_class.source_rank({ 'pos' => '7' })).to eq([7, false])
      expect(described_class.source_rank({})).to eq([0, false])
    end

    it 'marks a printed rank that is not a number' do
      expect(described_class.source_rank({ 'rank' => 'SQ' })).to eq([0, true])
    end

    it 'reads the same keys for a relay row (no relay-only rule)' do
      expect(described_class.source_rank({ 'position' => 4, 'relay' => true })).to eq([4, false])
    end
  end

  describe '.staged_rank' do
    it 'keeps the printed rank of a row valid for ranking' do
      expect(described_class.staged_rank(3, disqualified: false, out_of_race: nil)).to eq(3)
    end

    it 'stages 0 for a disqualified, out-of-race or timeless row, whatever the source prints', :aggregate_failures do
      expect(described_class.staged_rank(2, disqualified: true, out_of_race: false)).to eq(0)
      expect(described_class.staged_rank(2, disqualified: false, out_of_race: 'true')).to eq(0)
      expect(described_class.staged_rank(2, disqualified: false, out_of_race: false, timing_zero: true)).to eq(0)
    end
  end

  describe '#assign!' do
    let(:stats) { { ranks_computed: 0 } }
    let(:assigner) { described_class.new(stats:) }
    let(:event) { { 'ranks' => 'heat' } }

    def staged(key, seconds, rank:, disqualified: false, out_of_race: false)
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: "1-50SL-M45-F/#{key}", phase_file_path: '/tmp/rank-assigner-spec.json',
                                                           minutes: 0, seconds:, hundredths: 0, rank:, disqualified:, out_of_race:)
    end

    it 'ranks the pooled rows of a marked event with the competition ranking (ties shared, invalid rows 0)', :aggregate_failures do
      rows = { a: staged('A', 31, rank: 1), b: staged('B', 30, rank: 1), c: staged('C', 31, rank: 2),
               dsq: staged('D', 29, rank: 2, disqualified: true), out: staged('E', 28, rank: 3, out_of_race: true) }
      rows.each_value { |row| assigner.pool!(event, row, {}, '1-50SL-M45-F') }
      assigner.pool!({}, staged('F', 40, rank: 9), {}, '1-50SL-M45-F') # (an unmarked event: never pooled)
      assigner.assign!

      expect(rows.transform_values { |row| row.reload.rank }).to eq(a: 2, b: 1, c: 2, dsq: 0, out: 0)
      expect(stats[:ranks_computed]).to eq(3)
      expect(GogglesDb::DataImportMeetingIndividualResult.find_by(import_key: '1-50SL-M45-F/F').rank).to eq(9)
    end

    it 'computes no rank on a FINA or LEN source: the printed positions stay', :aggregate_failures do
      international = described_class.new(stats:, international: true)
      rows = [staged('A', 31, rank: 1), staged('B', 30, rank: 1)]
      rows.each { |row| international.pool!(event, row, {}, '1-50SL-M45-F') }
      international.assign!
      expect(rows.map { |row| row.reload.rank }).to eq([1, 1])
      expect(stats[:ranks_computed]).to eq(0)
      expect(international.international?).to be(true)
      expect(assigner.international?).to be(false)
    end
  end

  describe 'built by the populator' do
    let(:tmp_root) { Dir.mktmpdir }

    after(:each) { FileUtils.rm_rf(tmp_root) }

    def populator_for(folder)
      dir = File.join(tmp_root, folder)
      Import::Phase5Populator.new(source_path: File.join(dir, 'meet-lt4.json'), phase1_path: File.join(dir, 'meet-lt4-phase1.json'),
                                  phase2_path: File.join(dir, 'meet-lt4-phase2.json'), phase3_path: File.join(dir, 'meet-lt4-phase3.json'),
                                  phase4_path: File.join(dir, 'meet-lt4-phase4.json'))
    end

    it 'is international for a source in the folder of a FINA or LEN season, not otherwise', :aggregate_failures do
      fina = FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code: 'MASFINA'))
      fin = FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code: 'MASFIN'))
      expect(populator_for(fina.id.to_s).send(:rank_assigner).international?).to be(true)
      expect(populator_for(fin.id.to_s).send(:rank_assigner).international?).to be(false)
      expect(populator_for('misc').send(:rank_assigner).international?).to be(false)
    end
  end

  describe '.computed_ranks?' do
    it 'is true only for the events marked heat or event', :aggregate_failures do
      expect(described_class.computed_ranks?('ranks' => 'heat')).to be(true)
      expect(described_class.computed_ranks?('ranks' => 'event')).to be(true)
      expect(described_class.computed_ranks?({})).to be(false)
    end
  end

  it 'is the same constant the populator exposes' do
    expect(Import::Phase5Populator::COMPUTED_RANK_SCOPES).to equal(described_class::COMPUTED_RANK_SCOPES)
  end

  it 'keeps the binding version reachable from the populator' do
    # (the version of the whole build: the individual rules plus the relay binding, 0.10.128)
    expect(Import::Phase5Populator::BINDING_VERSION).to eq(Import::Phase5Steps::RelayBinder::BINDING_VERSION)
    expect(Import::Phase5Populator::BINDING_VERSION).to be > Import::Phase5Steps::IndividualBinder::BINDING_VERSION
  end
end
