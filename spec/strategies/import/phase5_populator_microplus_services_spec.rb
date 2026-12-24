# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# The LT4 written by the crawler of the new Microplus app (crawler/server/microplus-services-crawler.js; the fixture is
# its own output, checked by its mocha test) through Data-Fix Steps 1-5, in a LEN season: a session per day in a 50 m
# pool, the events on their day, the official places kept, a swim beyond the time limit (NT) with its time out of race.
RSpec.describe Import::Phase5Populator, type: :strategy do
  let(:season) do
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code: 'MASLEN'),
                               begin_date: Date.new(2026, 8, 18), end_date: Date.new(2026, 8, 24))
  end
  let(:categories_cache) { PdfResults::CategoriesCache.new(season) }
  let(:tmp_dir) { Dir.mktmpdir('microplus-services-chain-') }
  let(:source_path) { File.join(tmp_dir, season.id.to_s, '2026-08-20-European_Masters-lt4.json') }
  let(:resolver) { DataFix::SourceResolver.new }

  before(:each) do
    (20..75).step(5) { |age| create_category("M#{age}", age, age + 4) }
    [[80, 99], [160, 199], [200, 239]].each { |first, last| create_category("#{first}-#{last}", first, last, relay: true) }
    FileUtils.mkdir_p(File.dirname(source_path))
    FileUtils.cp(Rails.root.join('spec/fixtures/data_fix/microplus_services-lt4.json'), source_path)
    build_phases!
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def create_category(code, age_begin, age_end, relay: false)
    FactoryBot.create(:category_type, season:, code:, age_begin:, age_end:, relay:, undivided: false)
  end

  def phase_path(phase) = resolver.default_phase_path_for(source_path, phase)

  def phase_data(phase) = JSON.parse(File.read(phase_path(phase)))['data']

  def build_phases!
    options = { source_path:, lt_format: 4 }
    Import::Solvers::Phase1Solver.new(season:).build!(**options)
    Import::Solvers::TeamSolver.new(season:).build!(**options)
    Import::Solvers::SwimmerSolver.new(season:, categories_cache:).build!(**options, phase1_path: phase_path(1), phase2_path: phase_path(2))
    Import::Solvers::EventSolver.new(season:).build!(**options, phase1_path: phase_path(1))
  end

  def populate!
    described_class.new(source_path:, categories_cache:, progress: Import::Progress::Null.new,
                        **(1..4).to_h { |phase| [:"phase#{phase}_path", phase_path(phase)] }).populate!
  end

  it 'builds a session per day in one 50 m pool, with the events of the day, and every swimmer with a category', :aggregate_failures do
    sessions = phase_data(1)['meeting_session']
    expect(sessions.map { |session| session.values_at('session_order', 'scheduled_date') }).to eq([[1, '2026-08-20'], [2, '2026-08-21'], [3, '2026-08-22']])
    pools = sessions.pluck('swimming_pool')
    expect(pools.map { |pool| [pool['name'], pool['pool_type_id'], pool.dig('city', 'name')] }.uniq)
      .to eq([['x-bionic sphere', GogglesDb::PoolType::MT_50_ID, 'Šamorín']])

    days = phase_data(4)['sessions']
    expect(days.to_h { |day| [day['session_order'], day['events'].pluck('key')] }).to eq(1 => ['400MI'], 2 => ['50SL'], 3 => %w[S4X50MI M4X50SL])
    expect(days.flat_map { |day| day['events'].pluck('event_type_id') }).to all(be_present)

    expect(phase_data(3)['swimmers'].pluck('key')).to match_array(JSON.parse(File.read(source_path))['swimmers'].keys)
    expect(phase_data(3)['badges'].pluck('category_type_id')).to all(be_present)
  end

  describe 'Step 5' do
    let!(:stats) { populate! }
    let(:results) { GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).index_by { |row| row.swimmer_key.split('|')[1] } }
    let(:relays) { GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).to_a }

    def outcome_of(name) = results[name].then { |row| [row.rank, row.out_of_race, row.disqualified, row.notes, row.minutes, row.seconds, row.hundredths] }

    it 'stages every row on its day, the official places kept, four swimmers per relay', :aggregate_failures do
      expect(stats[:errors]).to be_empty
      expect(results.size).to eq(10)
      expect(results.values.map { |row| row.meeting_program_key.split('-').first(2) }.uniq).to contain_exactly(%w[1 400MI], %w[2 50SL])
      expect(relays.map(&:rank)).to contain_exactly(0, 3, 13, 17)
      legs = GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).group(:parent_import_key).count
      expect(legs.values).to eq([4, 4, 4, 4])
    end

    it 'keeps the time of a swim beyond the time limit out of race; a no-show and a disqualification have none', :aggregate_failures do
      expect(outcome_of('BATTAGLIA')).to eq([34, false, false, nil, 0, 38, 79])
      expect(outcome_of('FINOCCHIARO')).to eq([0, true, false, 'NT', 7, 46, 29])
      expect(GogglesDb::DataImportLap.where(parent_import_key: results['FINOCCHIARO'].import_key).count).to eq(7)
      expect(outcome_of('MESSINEO')).to eq([0, false, false, 'DNS', 0, 0, 0])
      expect(outcome_of('PIERVINCENTI')).to eq([0, false, true, 'Leg movements not always simultaneous', 0, 0, 0])
    end
  end
end
