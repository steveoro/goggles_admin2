# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Phase5Steps::ProgramRanks do
  let(:tmp_dir) { Dir.mktmpdir('program-ranks-') }
  let(:source_path) { File.join(tmp_dir, 'ranks-source-lt4.json') }
  let(:phase5_path) { File.join(tmp_dir, 'ranks-source-lt4-phase5.json') }
  let(:program_key) { '1-50SL-M45-F' }
  let(:meeting) { FactoryBot.create(:meeting) }
  let(:program) { health_individual_program(meeting) }

  before(:each) { write_meta({}) }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def write_meta(meta)
    File.write(phase5_path, JSON.generate('_meta' => meta, 'name' => 'phase5', 'programs' => []))
  end

  def stored_meta = JSON.parse(File.read(phase5_path))['_meta']
  def run(fresh: false, international: false) = described_class.new(source_path:, phase5_path:, fresh:, international:).call
  def ranks_of(*rows) = rows.map { |row| row.reload.rank }

  # (+attributes+: key (program key), program_id, bound_id and any staging column, e.g. disqualified)
  def stage(name, seconds, rank:, **attributes)
    key = attributes.delete(:key) || program_key
    GogglesDb::DataImportMeetingIndividualResult.create!(
      import_key: "#{key}/F|#{name}|Ada|1980|ZZ Team", phase_file_path: source_path, swimmer_key: "F|#{name}|Ada|1980|ZZ Team",
      meeting_program_key: key, meeting_program_id: attributes.delete(:program_id), meeting_individual_result_id: attributes.delete(:bound_id),
      minutes: 0, seconds:, hundredths: 0, rank:, **attributes
    )
  end

  def stage_relay(team, seconds, rank:, program_id: nil, bound_id: nil)
    GogglesDb::DataImportMeetingRelayResult.create!(
      import_key: "1-S4X50SL-160-199-F/#{team}-1'#{seconds}.00", phase_file_path: source_path, team_key: team,
      meeting_program_key: '1-S4X50SL-160-199-F', meeting_program_id: program_id, meeting_relay_result_id: bound_id,
      minutes: 1, seconds:, hundredths: 0, rank:
    )
  end

  def db_mir(seconds, **attributes)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank: 1,
                                                  disqualified: false, out_of_race: false, **attributes)
  end

  def overwrite_block(candidate_id, action, correction: true, purge: false)
    { 'correction_enabled' => correction, 'purge_enabled' => purge,
      'snapshot' => { 'version' => 4, 'candidates' => [{ 'id' => candidate_id, 'action' => action, 'target_state' => 'target_unbound',
                                                         'merge' => false }] } }
  end

  it 'changes nothing in a program whose printed ranks are the competition ranking of the times', :aggregate_failures do
    rows = [stage('AA', 30, rank: 1), stage('BB', 30, rank: 1), stage('CC', 31, rank: 3), stage('DD', 0, rank: 0, disqualified: true)]
    stats = run
    expect(ranks_of(*rows)).to eq([1, 1, 3, 0])
    expect(stats).to eq(ranks_recomputed: [], ranks_recomputed_count: 0, ranks_unverified: [], ranks_unverified_count: 0)
    expect(stored_meta['ranks']).to include('version' => 1, 'programs' => {}, 'printed' => {}, 'recomputed_count' => 0)
  end

  it 'recomputes a program whose printed ranks do not match the times and records printed vs computed', :aggregate_failures do
    first = stage('AA', 30, rank: 2)
    tie = stage('BB', 31, rank: 2)
    tie_too = stage('CC', 31, rank: 3)
    dsq = stage('DD', 29, rank: 4, disqualified: true)
    stats = run

    expect(ranks_of(first, tie, tie_too, dsq)).to eq([1, 2, 2, 0])
    expect(stats[:ranks_recomputed_count]).to eq(1)
    expect(stats[:ranks_recomputed]).to eq([{ 'program_key' => program_key, 'relay' => false, 'rows_count' => 2, 'rows' => [
                                             { 'import_key' => first.import_key, 'name' => 'AA Ada', 'time' => first.to_timing.to_s,
                                               'printed' => 2, 'computed' => 1 },
                                             { 'import_key' => tie_too.import_key, 'name' => 'CC Ada', 'time' => tie_too.to_timing.to_s,
                                               'printed' => 3, 'computed' => 2 }
                                           ] }])
    block = stored_meta['ranks']
    expect(block['programs']).to eq('individual' => { program_key => { 'status' => 'recomputed' } })
    expect(block['printed']).to eq('individual' => { first.import_key => 2, tie_too.import_key => 3 })
    expect(Import::Phase5Steps::RankNotes.new(block).note_for('individual', program_key, [first, tie, tie_too, dsq].map(&:reload)))
      .to eq(status: 'recomputed', changes: [['AA Ada', 2, 1], ['CC Ada', 3, 2]], missing: 0)
  end

  it 'keeps the printed ranks when the DB program holds a valid result the source lacks (unverified)', :aggregate_failures do
    lacking = db_mir(29)
    db_mir(40, disqualified: true) # (not valid for ranking: never counted as missing)
    rows = [stage('AA', 30, rank: 2, program_id: program.id), stage('BB', 31, rank: 4, program_id: program.id)]
    stats = run

    expect(ranks_of(*rows)).to eq([2, 4])
    expect(stats).to include(ranks_recomputed_count: 0, ranks_unverified_count: 1)
    expect(stats[:ranks_unverified].first).to include('program_key' => program_key, 'missing_count' => 1, 'missing_ids' => [lacking.id])
    expect(stored_meta.dig('ranks', 'programs')).to eq('individual' => { program_key => { 'status' => 'unverified', 'missing' => 1 } })
  end

  it 'recomputes when every valid DB result is bound by a staged row (of any program)', :aggregate_failures do
    elsewhere = db_mir(29)
    rows = [stage('AA', 30, rank: 2, program_id: program.id), stage('BB', 31, rank: 4, program_id: program.id)]
    stage('AA', 29, rank: 1, key: '1-50SL-M50-F', bound_id: elsewhere.id)
    run
    expect(ranks_of(*rows)).to eq([1, 2])
  end

  it 'follows the overwrite actions on a re-run: moved rows count as carried, kept rows restore the printed ranks', :aggregate_failures do
    candidate = db_mir(29)
    rows = [stage('AA', 30, rank: 2, program_id: program.id), stage('BB', 31, rank: 4, program_id: program.id)]
    write_meta('individual_result_overwrite' => overwrite_block(candidate.id, 'correct'))
    run(fresh: true)
    expect(ranks_of(*rows)).to eq([1, 2])

    # (the operator keeps the old row in the program: the program can't be checked any more)
    write_meta(stored_meta.merge('individual_result_overwrite' => overwrite_block(candidate.id, 'keep')))
    expect(described_class.new(source_path:, phase5_path:).stale?).to be(true)
    run
    expect(ranks_of(*rows)).to eq([2, 4])
    expect(stored_meta.dig('ranks', 'unverified_count')).to eq(1)
    expect(described_class.new(source_path:, phase5_path:).stale?).to be(false)

    # (back to a correction: recomputed again from the printed ranks)
    write_meta(stored_meta.merge('individual_result_overwrite' => overwrite_block(candidate.id, 'correct')))
    run
    expect(ranks_of(*rows)).to eq([1, 2])
  end

  it 'counts a deletion only while purge is on', :aggregate_failures do
    candidate = db_mir(29)
    rows = [stage('AA', 30, rank: 2, program_id: program.id), stage('BB', 31, rank: 4, program_id: program.id)]
    write_meta('individual_result_overwrite' => overwrite_block(candidate.id, 'delete', purge: false))
    expect(run[:ranks_unverified_count]).to eq(1)

    write_meta(stored_meta.merge('individual_result_overwrite' => overwrite_block(candidate.id, 'delete', purge: true)))
    expect(run[:ranks_recomputed_count]).to eq(1)
    expect(ranks_of(*rows)).to eq([1, 2])
  end

  it 'starts from the printed ranks again after a staging rebuild (fresh)' do
    row = stage('AA', 30, rank: 3)
    run
    expect(row.reload.rank).to eq(1)
    row.update_columns(rank: 5) # rubocop:disable Rails/SkipsModelValidations -- (what a new populate! stages)
    expect(run(fresh: true)[:ranks_recomputed].first['rows'].first).to include('printed' => 5, 'computed' => 1)
  end

  it 'ignores the stored printed ranks of an earlier staging run (new rows), without fresh' do
    stage('AA', 30, rank: 3)
    run
    GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).delete_all
    stage('AA', 30, rank: 1) # (a new row: a later creation time)
    expect(run).to include(ranks_recomputed_count: 0)
    expect(stored_meta.dig('ranks', 'printed')).to eq({})
  end

  it 'applies the same rule to the relay programs (bound by team only: an unbound valid relay is missing)', :aggregate_failures do
    relay = health_add_mrr(meeting)
    relay.update_columns(minutes: 1, seconds: 55, hundredths: 0, disqualified: false, out_of_race: false) # rubocop:disable Rails/SkipsModelValidations
    relay_program_id = relay.meeting_program_id
    fast = stage_relay('ZZ A', 50, rank: 2, program_id: relay_program_id)
    slow = stage_relay('ZZ B', 52, rank: 1, program_id: relay_program_id)
    expect(run[:ranks_unverified].first).to include('relay' => true, 'missing_ids' => [relay.id])
    expect(ranks_of(fast, slow)).to eq([2, 1])

    slow.update_columns(meeting_relay_result_id: relay.id) # rubocop:disable Rails/SkipsModelValidations
    run
    expect(ranks_of(fast, slow)).to eq([1, 2])
    expect(stored_meta.dig('ranks', 'programs', 'relay')).to eq('1-S4X50SL-160-199-F' => { 'status' => 'recomputed' })
  end

  it 'writes nothing when nothing is staged' do
    expect(run).to include(ranks_recomputed_count: 0, ranks_unverified_count: 0)
    expect(stored_meta).to eq({})
  end

  it 'runs on the Phase 5 file of a pipeline (refresh!, stale?)' do
    pipeline = instance_double(DataFix::Pipeline, source_path:, phase_path: phase5_path, season: meeting.season)
    stage('AA', 30, rank: 2)
    expect(described_class.stale?(pipeline)).to be(true)
    expect(described_class.refresh!(pipeline)[:ranks_recomputed_count]).to eq(1)
    expect(described_class.stale?(pipeline)).to be(false)
  end

  describe 'on a FINA or LEN source (official places of every nation: the ranks are kept as printed)' do
    let(:names) { Array.new(3) { FFaker::NameIT.unique.last_name.upcase } }

    it 'keeps the printed ranks of a program whose ranks do not follow the times', :aggregate_failures do
      rows = [stage(names[0], 30, rank: 1), stage(names[1], 31, rank: 5), stage(names[2], 32, rank: 9)]
      stats = run(international: true)
      expect(ranks_of(*rows)).to eq([1, 5, 9])
      expect(stats).to include(ranks_recomputed_count: 0, ranks_unverified_count: 0)
      expect(stored_meta['ranks']).to include('kept_count' => 1, 'recomputed_count' => 0, 'printed' => {},
                                              'programs' => { 'individual' => { program_key => { 'status' => 'kept' } } })
      expect(stored_meta.dig('ranks', 'kept', 0)).to include('program_key' => program_key, 'rows_count' => 2)
      expect(described_class.new(source_path:, phase5_path:, international: true).stale?).to be(false)
    end

    it 'keeps a printed rank 0 for a disqualified row' do
      rows = [stage(names[0], 30, rank: 4), stage(names[1], 31, rank: 0, disqualified: true)]
      run(international: true)
      expect(ranks_of(*rows)).to eq([4, 0])
    end

    it 'is stale when the stored block predates the kept status (Step 5 is rebuilt)' do
      stage(names[0], 30, rank: 3)
      run
      expect(described_class.new(source_path:, phase5_path:, international: true).stale?).to be(true)
    end

    # (0.20.44) the Step 5 alert shows the count only for such a block, else asks for a rebuild
    it 'says whether the stored block keeps every printed rank (RankNotes#printed_kept?)', :aggregate_failures do
      stage(names[0], 30, rank: 3)
      run
      expect(Import::Phase5Steps::RankNotes.new(stored_meta['ranks']).printed_kept?).to be(false)
      run(international: true)
      expect(Import::Phase5Steps::RankNotes.new(stored_meta['ranks']).printed_kept?).to be(true)
      expect(Import::Phase5Steps::RankNotes.new(nil).printed_kept?).to be(false)
    end

    it 'gives a kept note to the program card', :aggregate_failures do
      rows = [stage(names[0], 30, rank: 2), stage(names[1], 31, rank: 7)]
      run(international: true)
      notes = Import::Phase5Steps::RankNotes.new(stored_meta['ranks'])
      expect(notes.kept_count).to eq(1)
      expect(notes.kept.first).to include('program_key' => program_key)
      expect(notes.note_for('individual', program_key, rows.map(&:reload))).to eq(status: 'kept', changes: [], missing: 0)
    end

    it 'runs international from the season of the pipeline (refresh!, stale?)' do
      fina = FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code: 'MASFINA'))
      pipeline = instance_double(DataFix::Pipeline, source_path:, phase_path: phase5_path, season: fina)
      row = stage(names[0], 30, rank: 2)
      expect(described_class.refresh!(pipeline)[:ranks_recomputed_count]).to eq(0)
      expect(row.reload.rank).to eq(2)
      expect(described_class.stale?(pipeline)).to be(false)
    end
  end
end
