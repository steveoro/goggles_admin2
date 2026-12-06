# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# = PDF records -> LT4 -> Data-Fix (phases 1-5)
#
# A hand-made PdfResults::Records::Document (one individual event: two results with laps and a DSQ; one relay with
# four members, two of them swimming only the relay) is written by PdfResults::Lt4Writer into a temporary
# "<season_id>/" folder and run through the real Data-Fix consumers: Phase 1-4 solvers, then Import::Phase5Populator,
# which must stage the four relay swimmers and the relay laps. The staging rows live in the example transaction.
#
RSpec.describe PdfResults::Lt4Writer, type: :strategy do # rubocop:disable RSpec/SpecFilePathFormat -- path set by the plan
  include PdfRecordsHelpers

  let(:season) { GogglesDb::Season.find(242) }
  let(:categories_cache) { PdfResults::CategoriesCache.cached_for(season) }
  let(:tmp_dir) { Dir.mktmpdir('lt4-data-fix-spec-') }
  let(:source_path) { File.join(tmp_dir, season.id.to_s, '2025-03-15-Trofeo_ZZ_di_Prova-lt4.json') }
  let(:resolver) { DataFix::SourceResolver.new }

  let(:members) do
    [pdf_member('ZZPDFLT ANNA', '1980'), pdf_member('ZZPDFLT DORA', '1975'),
     pdf_member('ZZPDFLT ELENA', '1970'), pdf_member("ZZD'ANGELO CARLA", '1979')]
  end
  let(:document) do
    individual = [
      pdf_result(rank: '1', name: 'ZZPDFLT ANNA', year: '1980', team: 'ZZ Nuoto Prova', category: 'M45', timing: '1:10.50', score: '812,45',
                 laps: pdf_laps([50, '33.20', '33.20'])),
      pdf_result(rank: '2', name: 'ZZPDFLT BIANCA', year: '1982', team: 'ZZ Swim Test', category: 'M40', timing: '1:12.00',
                 laps: pdf_laps([50, '34.00', '34.00'])),
      pdf_result(status: 'Squal.', dsq_reason: 'Partenza anticipata', name: "ZZD'ANGELO CARLA", year: '1979', team: 'ZZ Nuoto Prova',
                 category: 'M45')
    ]
    relay = pdf_result(rank: '1', relay_name: 'ZZ Nuoto Prova A', team: 'ZZ Nuoto Prova', category: '160-199', timing: '2:20.00',
                       swimmers: members, laps: pdf_laps([50, '35.00', '35.00'], [100, '1:10.00', '35.00'], [150, '1:45.00', '35.00']))
    pdf_document(events: [pdf_event('100 m Stile Libero Femmine', individual), pdf_event('4x50 m Stile Libero Femmine', [relay])])
  end
  let(:lt4) do
    described_class.call(document, season_id: season.id, link: { 'meetingName' => 'Trofeo ZZ di Prova', 'dates' => '2025-03-15' },
                                   categories: categories_cache)
  end
  let(:relay_keys) { lt4['events'].last['results'].first['laps'].pluck('swimmer') }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase_path(phase)
    resolver.default_phase_path_for(source_path, phase)
  end

  def phase_data(phase)
    JSON.parse(File.read(phase_path(phase)))['data']
  end

  # Phases 1-4 as the Data-Fix review actions build them.
  def build_phases!
    write_source!
    Import::Solvers::Phase1Solver.new(season:).build!(source_path:, lt_format: 4)
    Import::Solvers::TeamSolver.new(season:).build!(source_path:, lt_format: 4)
    Import::Solvers::SwimmerSolver.new(season:, categories_cache:).build!(
      source_path:, lt_format: 4, phase1_path: phase_path(1), phase2_path: phase_path(2)
    )
    Import::Solvers::EventSolver.new(season:).build!(source_path:, lt_format: 4, phase1_path: phase_path(1))
  end

  def write_source!
    FileUtils.mkdir_p(File.dirname(source_path))
    File.write(source_path, JSON.pretty_generate(lt4))
  end

  def populate!
    Import::Phase5Populator.new(source_path:, phase1_path: phase_path(1), phase2_path: phase_path(2), phase3_path: phase_path(3),
                                phase4_path: phase_path(4), categories_cache:).populate!
  end

  it 'is detected as a native LT4 file by the source resolver' do
    build_phases!
    expect(resolver.detect_layout_type(source_path)).to eq(4)
  end

  it 'feeds phases 1-4: header, teams, every swimmer (relay-only ones included) and the events', :aggregate_failures do
    build_phases!
    expect(phase_data(1)).to include('name' => 'Trofeo ZZ di Prova', 'season_id' => 242)
    expect(phase_data(1)['dateYear1'].to_s).to eq('2025')
    expect(phase_data(2)['teams'].pluck('key')).to contain_exactly('ZZ Nuoto Prova', 'ZZ Swim Test')

    phase3_keys = phase_data(3)['swimmers'].pluck('key')
    expect(phase3_keys).to include(*relay_keys)
    expect(relay_keys).to eq(['F|ZZPDFLT|ANNA|1980|ZZ Nuoto Prova', 'F|ZZPDFLT|DORA|1975|ZZ Nuoto Prova',
                              'F|ZZPDFLT|ELENA|1970|ZZ Nuoto Prova', "F|ZZD'ANGELO|CARLA|1979|ZZ Nuoto Prova"])

    event_keys = phase_data(4)['sessions'].flat_map { |session| Array(session['events']) }.pluck('key')
    expect(event_keys).to contain_exactly('100SL', 'S4X50SL')
  end

  it 'stages the individual results with their laps and the DSQ with its label', :aggregate_failures do
    build_phases!
    stats = populate!
    expect(stats[:errors]).to be_empty

    # (ranks 1 and 2 printed across two categories: the event is marked "ranks": "event" and Phase 5 ranks each
    # category by timing, so BIANCA is first of the M40)
    expect(lt4['events'].first['ranks']).to eq('event')
    mirs = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).order(:rank)
    expect(mirs.map { |mir| [mir.swimmer_key, mir.rank, mir.disqualified, mir.standard_points.to_f, mir.notes] }).to contain_exactly(
      ["F|ZZD'ANGELO|CARLA|1979|ZZ Nuoto Prova", 0, true, 0.0, 'Partenza anticipata'],
      ['F|ZZPDFLT|ANNA|1980|ZZ Nuoto Prova', 1, false, 812.45, nil],
      ['F|ZZPDFLT|BIANCA|1982|ZZ Swim Test', 1, false, 0.0, nil]
    )
    expect(stats[:ranks_computed]).to eq(2)
    laps = GogglesDb::DataImportLap.where(phase_file_path: source_path)
    expect(laps.map { |lap| [lap.length_in_meters, lap.seconds_from_start, lap.hundredths_from_start] }).to contain_exactly([50, 33, 20], [50, 34, 0])
  end

  it 'stages the four relay swimmers and the relay laps (exit criterion)', :aggregate_failures do
    build_phases!
    stats = populate!
    expect(stats[:errors]).to be_empty
    expect(stats[:relay_results_created]).to eq(1)
    expect(stats[:relay_swimmers_created]).to eq(4)

    mrr = GogglesDb::DataImportMeetingRelayResult.find_by(phase_file_path: source_path)
    expect([mrr.rank, mrr.minutes, mrr.seconds, mrr.hundredths]).to eq([1, 2, 20, 0])

    swimmers = GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).order(:relay_order)
    expect(swimmers.map { |rs| [rs.relay_order, rs.swimmer_key, rs.length_in_meters, rs.seconds, rs.hundredths] }).to eq(
      relay_keys.each_with_index.map { |key, idx| [idx + 1, key, (idx + 1) * 50, 35, 0] }
    )

    laps = GogglesDb::DataImportRelayLap.where(phase_file_path: source_path).order(:length_in_meters)
    expect(laps.map { |lap| [lap.length_in_meters, lap.seconds_from_start, lap.minutes_from_start] }).to eq(
      [[50, 35, 0], [100, 10, 1], [150, 45, 1], [200, 20, 2]]
    )
  end

  context 'with heat positions only (a FIN heat sheet without a summary listing)' do
    let(:document) do
      results = [
        pdf_result(rank: '1', heat: '1', name: 'ZZHEAT ADA', year: '1980', team: 'ZZ Team', category: 'M45', timing: '31.00'),
        pdf_result(rank: '2', heat: '1', name: 'ZZHEAT BEA', year: '1980', team: 'ZZ Team', category: 'M45', timing: '32.00'),
        pdf_result(rank: '3', heat: '1', name: 'ZZHEAT CLEO', year: '1975', team: 'ZZ Team', category: 'M50', timing: '33.00'),
        pdf_result(rank: '1', heat: '2', name: 'ZZHEAT DEA', year: '1980', team: 'ZZ Team', category: 'M45', timing: '30.00'),
        pdf_result(rank: '2', heat: '2', name: 'ZZHEAT EVA', year: '1980', team: 'ZZ Team', category: 'M45', timing: '31.00'),
        pdf_result(status: 'Squal.', heat: '2', name: 'ZZHEAT FEDE', year: '1980', team: 'ZZ Team', category: 'M45')
      ]
      pdf_document(events: [pdf_event('50 m Stile Libero Femmine', results)])
    end

    it 'ranks each category + gender by timing in Phase 5 (ties share a rank, a DSQ gets 0)', :aggregate_failures do
      expect(lt4['events'].first['ranks']).to eq('heat')
      build_phases!
      stats = populate!
      expect(stats).to include(errors: [], ranks_computed: 5)
      ranks = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path)
                                                          .to_h { |mir| [mir.swimmer_key.split('|')[2], [mir.meeting_program_key, mir.rank]] }
      expect(ranks).to eq('DEA' => ['1-50SL-M45-F', 1], 'ADA' => ['1-50SL-M45-F', 2], 'EVA' => ['1-50SL-M45-F', 2],
                          'BEA' => ['1-50SL-M45-F', 4], 'FEDE' => ['1-50SL-M45-F', 0], 'CLEO' => ['1-50SL-M50-F', 1])
    end
  end

  context 'with relay legs of unknown split' do
    let(:document) do
      relay = pdf_result(rank: '1', relay_name: 'ZZ Nuoto Prova A', team: 'ZZ Nuoto Prova', category: '160-199', timing: '2:20.00',
                         swimmers: members, laps: pdf_laps([50, '35.00', '35.00']))
      pdf_document(events: [pdf_event('4x50 m Stile Libero Femmine', [relay])])
    end

    it 'stages NULL (not 0) for the unknown leg times and keeps the known ones', :aggregate_failures do
      expect(relay_keys.size).to eq(4)
      build_phases!
      expect(populate!).to include(errors: [], relay_swimmers_created: 4)

      swimmers = GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).order(:relay_order)
      expect(swimmers.map { |rs| [rs.relay_order, rs.minutes, rs.seconds, rs.hundredths] }).to eq(
        [[1, 0, 35, 0], [2, nil, nil, nil], [3, nil, nil, nil], [4, nil, nil, nil]]
      )
      laps = GogglesDb::DataImportRelayLap.where(phase_file_path: source_path).order(:length_in_meters)
      expect(laps.map { |lap| [lap.length_in_meters, lap.seconds, lap.seconds_from_start, lap.minutes_from_start] }).to eq(
        [[50, 35, 35, 0], [100, nil, nil, nil], [150, nil, nil, nil], [200, nil, 20, 2]]
      )
    end
  end

  context 'without any printed gender' do
    let(:document) do
      members = [pdf_member('ZZNOGEN PAT', '1980'), pdf_member('ZZNOGEN BEA', '1980'), pdf_member('ZZNOGEN CLEO', '1980'), pdf_member('ZZNOGEN DEA', '1980')]
      pdf_document(events: [
                     pdf_event('100 Rana', [pdf_result(rank: '1', name: 'ZZNOGEN PAT', year: '1980', team: 'ZZ Team', category: 'M45', timing: '1:30.00')]),
                     pdf_event('4x50 Stile Libero', [pdf_result(rank: '1', team: 'ZZ Team', timing: '2:30.00', category: '160-199', swimmers: members)])
                   ])
    end

    it 'keeps the gender-less keys through phases 3 and 5 (no default gender), never staging a relay of unknown gender', :aggregate_failures do
      build_phases!
      expect(phase_data(3)['swimmers'].map { |swimmer| [swimmer['key'], swimmer['gender_type_code']] }).to include(['|ZZNOGEN|PAT|1980|ZZ Team', nil])

      stats = populate!
      expect(stats).to include(mir_created: 1, relay_swimmers_created: 0, errors: [])
      expect(GogglesDb::DataImportMeetingIndividualResult.find_by(phase_file_path: source_path).meeting_program_key).to eq('1-100RA-M45-')
      expect(stats[:relay_categories]).to include(gender_unresolved: 1, not_staged: 1)
    end

    it 'stages the relay with the gender-less member keys once the operator sets their gender in Phase 3', :aggregate_failures do
      build_phases!
      phase3 = JSON.parse(File.read(phase_path(3)))
      phase3['data']['swimmers'].each { |row| row['gender_type_code'] = 'F' if row['key'].start_with?('|ZZNOGEN|') }
      File.write(phase_path(3), JSON.generate(phase3))

      expect(populate!).to include(relay_swimmers_created: 4, errors: [])
      expect(GogglesDb::DataImportMeetingRelayResult.find_by(phase_file_path: source_path).meeting_program_key).to end_with('-160-199-F')
      expect(GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).order(:relay_order).pluck(:swimmer_key))
        .to eq(['|ZZNOGEN|PAT|1980|ZZ Team', '|ZZNOGEN|BEA|1980|ZZ Team', '|ZZNOGEN|CLEO|1980|ZZ Team', '|ZZNOGEN|DEA|1980|ZZ Team'])
    end

    it 'takes the gender the operator sets in Phase 3 into the staged result and its program' do
      build_phases!
      phase3 = JSON.parse(File.read(phase_path(3)))
      swimmer = phase3['data']['swimmers'].find { |row| row['key'] == '|ZZNOGEN|PAT|1980|ZZ Team' }
      swimmer['gender_type_code'] = 'F' # (what the Step 3 card saves)
      File.write(phase_path(3), JSON.generate(phase3))

      expect(populate!).to include(mir_created: 1, errors: [])
      mir = GogglesDb::DataImportMeetingIndividualResult.find_by(phase_file_path: source_path)
      expect([mir.meeting_program_key, mir.swimmer_key]).to eq(['1-100RA-M45-F', '|ZZNOGEN|PAT|1980|ZZ Team'])
    end
  end
end
