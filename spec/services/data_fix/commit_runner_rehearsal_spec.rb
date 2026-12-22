# frozen_string_literal: true

require 'rails_helper'
require 'digest'

# The commit rehearsal (plan phase E): the real commit path of a re-import, rolled back at its last step. Fixture: the
# re-import corrections of main_reimport_corrections_spec (a no-time result staged in another category, corrected in
# place by the overwrite reconciler), under a temporary folder.
RSpec.describe DataFix::CommitRunner do
  let(:tmp_dir) { Dir.mktmpdir('rehearsal-') }
  let(:src_path) { File.join(tmp_dir, 'reimport-lt4.json').tap { |path| File.write(path, '{}') } }
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID, edition_type_id: GogglesDb::EditionType::YEARLY_ID,
                               timing_type_id: GogglesDb::TimingType::AUTOMATIC_ID)
  end
  let!(:cat_m25) { FactoryBot.create(:category_type, season:, code: 'M25', age_begin: 25, age_end: 29) }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:meeting_session) { FactoryBot.create(:meeting_session, meeting:, session_order: 1) }
  let(:event100) { FactoryBot.create(:meeting_event, meeting_session:, event_type: GogglesDb::EventType.find_by(code: '100SL')) }
  let(:program_m25) { FactoryBot.create(:meeting_program, meeting_event: event100, category_type: cat_m25, gender_type: GogglesDb::GenderType.male) }
  let(:team) { FactoryBot.create(:team) }
  let(:affiliation) { FactoryBot.create(:team_affiliation, team:, season:) }
  let(:swimmer) { FactoryBot.create(:swimmer, gender_type: GogglesDb::GenderType.male) }
  let!(:badge) { FactoryBot.create(:badge, swimmer:, season:, team:, team_affiliation: affiliation, category_type: cat_m25) }
  let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }
  let(:runner) { described_class.new(source_path: src_path) }

  before(:each) { FactoryBot.create(:category_type, season:, code: 'M30', age_begin: 30, age_end: 34) }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase_path(phase) = File.join(tmp_dir, "reimport-lt4-phase#{phase}.json")
  def swimmer_key = "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}"

  def existing_result(program, seconds:, laps: [], **attributes)
    mir = FactoryBot.create(:meeting_individual_result, meeting_program: program, badge:, swimmer:, team:, team_affiliation: affiliation,
                                                        rank: 2, minutes: 0, seconds:, hundredths: 0, disqualification_code_type: nil, **attributes)
    laps.each do |length, lap_seconds|
      FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: program, swimmer:, team:, length_in_meters: length,
                              minutes: 0, seconds: lap_seconds, hundredths: 0, minutes_from_start: 0, seconds_from_start: lap_seconds,
                              hundredths_from_start: 0, reaction_time: 0)
    end
    mir
  end

  def stage_result(program_key, seconds:, laps: [], **attributes)
    import_key = "#{program_key}/#{swimmer_key}"
    row = FactoryBot.create(:data_import_meeting_individual_result, import_key:, meeting_program_key: program_key, phase_file_path: src_path,
                                                                    meeting_program_id: nil, swimmer_id: swimmer.id, team_id: team.id, badge_id: badge.id,
                                                                    swimmer_key:, team_key: team.name, meeting_individual_result_id: nil, rank: 1,
                                                                    minutes: 0, seconds:, hundredths: 0, **attributes)
    laps.each do |length, lap_seconds|
      FactoryBot.create(:data_import_lap, parent_import_key: import_key, import_key: "#{import_key}/#{length}", meeting_individual_result_key: import_key,
                                          phase_file_path: src_path, meeting_individual_result_id: nil, length_in_meters: length, minutes: 0,
                                          seconds: lap_seconds, hundredths: 0, minutes_from_start: 0, seconds_from_start: lap_seconds, hundredths_from_start: 0)
    end
    row
  end

  def overwrite_block
    rows = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: src_path).to_a
    { 'correction_enabled' => true, 'purge_enabled' => false,
      'snapshot' => reconciler.snapshot(reconciler.new(meeting_id: meeting.id, import_rows: rows).discover) }
  end

  def write_json(phase, data) = File.write(phase_path(phase), JSON.pretty_generate('_meta' => {}, 'data' => data))

  # Phase files of the re-import (existing meeting, session, event, team, affiliation, swimmer and badge).
  def write_phase_files!(category_code: 'M30')
    [phase1_data, phase2_data, phase3_data, phase4_data].each.with_index(1) { |data, phase| write_json(phase, data) }
    programs = [{ 'session_order' => 1, 'event_key' => '100SL', 'event_code' => '100SL', 'category_code' => category_code, 'gender_code' => 'M',
                  'relay' => false }]
    meta = { 'populate' => { 'binding_version' => Import::Phase5Populator::BINDING_VERSION }, 'individual_result_overwrite' => overwrite_block }
    File.write(phase_path(5), JSON.pretty_generate('name' => 'phase5', 'programs' => programs, '_meta' => meta))
  end

  def phase1_data
    { 'id' => meeting.id, 'season_id' => season.id, 'name' => meeting.description,
      'meeting_session' => [{ 'id' => meeting_session.id, 'session_order' => 1, 'description' => meeting_session.description,
                              'day_part_type_id' => meeting_session.day_part_type_id }] }
  end

  def phase2_data
    { 'teams' => [{ 'key' => team.name, 'name' => team.name, 'editable_name' => team.editable_name, 'team_id' => team.id }],
      'team_affiliations' => [{ 'team_key' => team.name, 'season_id' => season.id, 'team_id' => team.id, 'team_affiliation_id' => affiliation.id,
                                'name' => team.name }] }
  end

  def phase3_data
    { 'season_id' => season.id, 'swimmers' => [{ 'key' => swimmer_key, 'swimmer_id' => swimmer.id }],
      'badges' => [{ 'swimmer_key' => swimmer_key, 'team_key' => team.name, 'season_id' => season.id, 'swimmer_id' => swimmer.id,
                     'team_id' => team.id, 'category_type_id' => cat_m25.id, 'category_type_code' => 'M25', 'badge_id' => badge.id }] }
  end

  def phase4_data
    event = { 'key' => '100SL', 'session_order' => 1, 'meeting_event_id' => event100.id, 'event_type_id' => event100.event_type_id,
              'event_order' => event100.event_order, 'heat_type_id' => event100.heat_type_id }
    { 'sessions' => [{ 'session_order' => 1, 'events' => [event] }] }
  end

  def touched_models
    [GogglesDb::Meeting, GogglesDb::MeetingSession, GogglesDb::MeetingEvent, GogglesDb::MeetingProgram, GogglesDb::MeetingIndividualResult,
     GogglesDb::Lap, GogglesDb::MeetingRelayResult, GogglesDb::MeetingRelaySwimmer, GogglesDb::Team, GogglesDb::TeamAffiliation,
     GogglesDb::Swimmer, GogglesDb::Badge]
  end

  # Row counts of the tables a commit writes, and a digest of the rows of the meeting and of its swimmer, team and badge.
  def db_state
    [touched_models.to_h { |model| [model.name, model.unscoped.count] }, Digest::SHA256.hexdigest(touched_rows.inspect)]
  end

  def touched_rows
    scopes = { GogglesDb::Meeting => { id: meeting.id }, GogglesDb::MeetingProgram => { meeting_event_id: event100.id },
               GogglesDb::MeetingIndividualResult => { swimmer_id: swimmer.id }, GogglesDb::Lap => { swimmer_id: swimmer.id },
               GogglesDb::Badge => { swimmer_id: swimmer.id }, GogglesDb::Swimmer => { id: swimmer.id }, GogglesDb::Team => { id: team.id } }
    scopes.map { |model, conditions| model.unscoped.where(conditions).order(:id).map(&:attributes) }
  end

  def files_state
    sleep(0.02) # (stay clear of the file system timestamp granularity)
    Dir.glob(File.join(tmp_dir, '**', '*')).index_with { |path| [File.mtime(path), Digest::SHA256.file(path).hexdigest] }
  end

  describe 'a re-import that would commit' do
    let!(:old_mir) { existing_result(program_m25, seconds: 0, laps: [[50, 15]], disqualified: true) }

    before(:each) do
      stage_result('1-100SL-M30-M', seconds: 0, disqualified: true, laps: [[50, 15]])
      write_phase_files!
      allow(Outbox::Writer).to receive(:write!)
      allow(Health::SeasonRunJob).to receive(:enqueue)
      allow(DataFix::CommitArchiver).to receive(:finalize)
    end

    it 'runs the commit path to its end and rolls it back', :aggregate_failures do
      rehearsal = runner.call(rehearse: true)

      expect(rehearsal).to be_rehearsed
      expect(rehearsal.error_message).to be_nil
      expect(rehearsal.meeting_id).to eq(meeting.id)
      expect(rehearsal.stats).to include(mirs_reassigned: 1, mirs_created: 0, errors: [])
      expect(rehearsal.sql.lines.first.chomp).to eq(described_class::REHEARSAL_SQL_HEADER)
      expect(rehearsal.sql).to include('UPDATE `meeting_individual_results`')
      expect(rehearsal.sql).to end_with('ROLLBACK;')
      expect(rehearsal.sql).not_to match(/COMMIT;\s*\z/)
      expect(rehearsal.checks.pluck('key')).to eq(DataFix::CommitRehearsal::Checks::CHECKS)
      expect(old_mir.reload.meeting_program_id).to eq(program_m25.id)
    end

    it 'runs the meeting checks inside the transaction (they see the program the correction emptied)' do
      rehearsal = runner.call(rehearse: true)
      expect(rehearsal.checks.find { |check| check['key'] == 'empty_programs' }).to include('count' => 0)
      expect(rehearsal.checks.find { |check| check['key'] == 'duplicate_results' }).to include('count' => 0, 'ids' => [])
    end

    it 'leaves the DB as it was: row counts and the rows of the meeting, swimmer, team and badge' do
      before = db_state
      runner.call(rehearse: true)
      expect(db_state).to eq(before)
    end

    it 'leaves no file behind: no Outbox script, no commit log, no archived or changed source or phase file', :aggregate_failures do
      before = files_state
      runner.call(rehearse: true)
      expect(files_state).to eq(before)
      expect(File).not_to exist(runner.log_full_path)
      expect(Outbox::Writer).not_to have_received(:write!)
      expect(DataFix::CommitArchiver).not_to have_received(:finalize)
    end

    it 'registers no script, records no commit event, bumps no DB generation, queues no health run, keeps the source stage', :aggregate_failures do
      generation = DataFix::Pipeline.db_generation
      expect { runner.call(rehearse: true) }.not_to(change { [Ops::SqlScript.count, Ops::CommitReport.count, Ops::PipelineSource.where(stage: 'committed').count] })
      expect(Ops::Event.where(kind: %w[datafix.committed datafix.commit_failed datafix.archive_failed])).to be_empty
      expect(DataFix::Pipeline.db_generation).to eq(generation)
      expect(Health::SeasonRunJob).not_to have_received(:enqueue)
    end
  end

  describe 'a re-import whose commit fails' do
    before(:each) do
      existing_result(program_m25, seconds: 31)
      stage_result('1-100SL-M99-M', seconds: 31)
      write_phase_files!(category_code: 'M99')
    end

    it 'reports the error and the phase to review, and leaves the DB as it was', :aggregate_failures do
      before = db_state
      rehearsal = runner.call(rehearse: true)
      expect(rehearsal.state).to eq('failed')
      expect(rehearsal.error_message).to start_with('Phase 6 commit failed:')
      expect(rehearsal.stats[:errors]).not_to be_empty
      expect(rehearsal.sql).to end_with('ROLLBACK;')
      expect(db_state).to eq(before)
    end
  end

  it 'is refused, like the commit, when a phase file is missing' do
    stage_result('1-100SL-M30-M', seconds: 31)
    rehearsal = runner.call(rehearse: true)
    expect(rehearsal).to have_attributes(state: 'refused', error_message: I18n.t('data_import.data_fix.missing_phase_files', list: '1, 2, 3, 4, 5'))
  end

  describe 'through DataFixCommitJob (DataFix::CommitRehearsal)' do
    let(:ok_guards) { DataFix::Guards::Result.new(level: :ok, reasons: [], verdict: nil, acknowledged: false) }
    let(:user) { FactoryBot.create(:user) }

    before(:each) do
      existing_result(program_m25, seconds: 0, laps: [[50, 15]], disqualified: true)
      stage_result('1-100SL-M30-M', seconds: 0, disqualified: true, laps: [[50, 15]])
      write_phase_files!
      allow(DataFix::Guards).to receive(:check).and_return(ok_guards)
      allow(Import::CommitPreflight).to receive(:new)
        .and_return(instance_double(Import::CommitPreflight, call: Import::CommitPreflight::Result.new(errors: [], warnings: [])))
    end

    it 'stores the outcome, the statement counts and the SQL, and records the rehearsal event', :aggregate_failures do
      DataFix::CommitRehearsal.request!(source_path: src_path, file_path: src_path, user_id: user.id)
      expect { DataFixCommitJob.perform_now(rehearsal_source: src_path) }.not_to change(Ops::CommitReport, :count)

      rehearsal = DataFix::CommitRehearsal.for(src_path)
      expect(rehearsal).to have_attributes(status: 'rehearsed', meeting_id: meeting.id, error: nil)
      expect(rehearsal.statements['meeting_individual_results']).to include('update' => be_positive, 'delete' => 0)
      expect(rehearsal.stats).to include(mirs_reassigned: 1)
      expect(rehearsal.sql).to end_with('ROLLBACK;')
      expect(rehearsal).not_to be_outdated
      expect(Ops::Event.where(kind: 'datafix.rehearsed', subject_key: src_path)).to exist
      expect(Ops::SqlScript.count).to eq(0)
    end

    it 'is refused by the guards like a commit, without running anything' do
      allow(DataFix::Guards).to receive(:check)
        .and_return(DataFix::Guards::Result.new(level: :block, reasons: ['remote ahead'], verdict: nil, acknowledged: false))
      allow(described_class).to receive(:new).and_call_original
      DataFix::CommitRehearsal.request!(source_path: src_path, file_path: src_path, user_id: user.id)
      DataFixCommitJob.perform_now(rehearsal_source: src_path)
      expect(DataFix::CommitRehearsal.for(src_path)).to have_attributes(status: 'refused', error: /remote ahead/)
      expect(described_class).not_to have_received(:new)
    end

    it 'passes the confirmation of the relays left out to the preflight (0.20.56)' do
      DataFix::CommitRehearsal.request!(source_path: src_path, file_path: src_path, user_id: user.id, relays_ack: true)
      DataFixCommitJob.perform_now(rehearsal_source: src_path)
      expect(Import::CommitPreflight).to have_received(:new).with(hash_including(create_anyway: false, relays_ack: true))
    end

    it 'runs a request once (a second perform finds it no longer queued)' do
      DataFix::CommitRehearsal.request!(source_path: src_path, file_path: src_path, user_id: user.id)
      allow(described_class).to receive(:new).and_call_original
      2.times { DataFixCommitJob.perform_now(rehearsal_source: src_path) }
      expect(described_class).to have_received(:new).once
    end
  end
end
