# frozen_string_literal: true

require 'rails_helper'

# Re-import corrections (0.10.121), end to end: Phase 5 staging rows -> overwrite reconciler snapshot -> Phase 6
# commit -> DB rows and SQL log. The re-imported source is the truth: a wrong existing result is corrected, not
# duplicated.
RSpec.describe Import::Committers::Main do
  let(:tmp_dir) { Dir.mktmpdir }
  let(:src_path) { File.join(tmp_dir, 'reimport-lt4.json').tap { |path| File.write(path, '{}') } }
  let(:committer) do
    described_class.new(source_path: src_path, **(1..5).to_h { |phase| [:"phase#{phase}_path", phase_path(phase)] })
  end
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID, edition_type_id: GogglesDb::EditionType::YEARLY_ID,
                               timing_type_id: GogglesDb::TimingType::AUTOMATIC_ID)
  end
  let!(:cat_m25) { FactoryBot.create(:category_type, season:, code: 'M25', age_begin: 25, age_end: 29) }
  let!(:cat_m30) { FactoryBot.create(:category_type, season:, code: 'M30', age_begin: 30, age_end: 34) }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:meeting_session) { FactoryBot.create(:meeting_session, meeting:, session_order: 1) }
  let(:event100) { FactoryBot.create(:meeting_event, meeting_session:, event_type: GogglesDb::EventType.find_by(code: '100SL')) }
  let(:program_m25) { create_program(cat_m25) }
  let(:team) { FactoryBot.create(:team) }
  let(:affiliation) { FactoryBot.create(:team_affiliation, team:, season:) }
  let(:swimmer) { FactoryBot.create(:swimmer, gender_type: GogglesDb::GenderType.male) }
  let(:team_key) { team.name }
  let!(:badge) { FactoryBot.create(:badge, swimmer:, season:, team:, team_affiliation: affiliation, category_type: cat_m25) }
  let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase_path(phase) = File.join(tmp_dir, "reimport-lt4-phase#{phase}.json")
  def swimmer_key = "M|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}"
  def mirs_of_swimmer = GogglesDb::MeetingIndividualResult.unscoped.where(swimmer_id: swimmer.id)
  def laps_of(mir) = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir.id).order(:length_in_meters)

  def create_program(category, gender: GogglesDb::GenderType.male)
    FactoryBot.create(:meeting_program, meeting_event: event100, category_type: category, gender_type: gender)
  end

  def program_for(category, gender: GogglesDb::GenderType.male)
    GogglesDb::MeetingProgram.find_by(meeting_event_id: event100.id, category_type_id: category.id, gender_type_id: gender.id)
  end

  # An existing result of the first import; +laps+: [[length, seconds]] (0 seconds = a zero-time lap).
  def existing_result(program, seconds:, laps: [], **attributes)
    mir = FactoryBot.create(:meeting_individual_result, meeting_program: program, badge:, swimmer:, team:, team_affiliation: affiliation,
                                                        rank: 2, minutes: 0, seconds:, hundredths: 0, disqualification_code_type: nil,
                                                        **attributes)
    laps.each do |length, lap_seconds|
      FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: program, swimmer:, team:, length_in_meters: length,
                              minutes: 0, seconds: lap_seconds, hundredths: 0, minutes_from_start: 0, seconds_from_start: lap_seconds,
                              hundredths_from_start: 0, reaction_time: 0)
    end
    mir
  end

  # A staged row of the re-import; +bound_to+: the existing result bound by Phase 5; +laps+: [[length, seconds]]
  # (0 seconds = a staged lap without any time).
  def stage_result(program_key, seconds:, bound_to: nil, laps: [], **attributes)
    import_key = "#{program_key}/#{swimmer_key}"
    defaults = { import_key:, meeting_program_key: program_key, phase_file_path: src_path, meeting_program_id: bound_to&.meeting_program_id,
                 swimmer_id: swimmer.id, team_id: team.id, badge_id: badge.id, swimmer_key:, team_key:,
                 meeting_individual_result_id: bound_to&.id, rank: 1, minutes: 0, seconds:, hundredths: 0 }
    row = FactoryBot.create(:data_import_meeting_individual_result, **defaults, **attributes)
    laps.each do |length, lap_seconds|
      FactoryBot.create(:data_import_lap, parent_import_key: import_key, import_key: "#{import_key}/#{length}",
                                          meeting_individual_result_key: import_key, phase_file_path: src_path,
                                          meeting_individual_result_id: nil, length_in_meters: length, minutes: 0, seconds: lap_seconds,
                                          hundredths: 0, minutes_from_start: 0, seconds_from_start: lap_seconds, hundredths_from_start: 0)
    end
    row
  end

  def staged_rows = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: src_path).to_a
  def discover = reconciler.new(meeting_id: meeting.id, import_rows: staged_rows).discover
  def current_snapshot = reconciler.snapshot(discover)

  def overwrite_block(snapshot = current_snapshot, correction: true, purge: false)
    { 'correction_enabled' => correction, 'purge_enabled' => purge, 'snapshot' => snapshot }
  end

  def write_json(phase, data, meta: {})
    File.write(phase_path(phase), JSON.pretty_generate('_meta' => meta, 'data' => data))
  end

  # Phase files of the re-import: existing meeting, session, event, team, affiliation, swimmer and badge.
  def write_phase_files!(programs:, overwrite: overwrite_block, source_meta: nil)
    File.write(src_path, JSON.generate('_meta' => source_meta)) if source_meta
    [phase1_data, phase2_data, phase3_data, phase4_data].each.with_index(1) { |data, phase| write_json(phase, data) }
    meta = { 'populate' => { 'binding_version' => Import::Phase5Populator::BINDING_VERSION } }
    meta['individual_result_overwrite'] = overwrite if overwrite
    File.write(phase_path(5), JSON.pretty_generate('name' => 'phase5', 'programs' => programs, '_meta' => meta))
  end

  def phase1_data
    { 'id' => meeting.id, 'season_id' => season.id, 'name' => meeting.description,
      'meeting_session' => [{ 'id' => meeting_session.id, 'session_order' => 1, 'description' => meeting_session.description,
                              'day_part_type_id' => meeting_session.day_part_type_id }] }
  end

  def phase2_data
    { 'teams' => [{ 'key' => team_key, 'name' => team.name, 'editable_name' => team.editable_name, 'team_id' => team.id }],
      'team_affiliations' => [{ 'team_key' => team_key, 'season_id' => season.id, 'team_id' => team.id,
                                'team_affiliation_id' => affiliation.id, 'name' => team.name }] }
  end

  def phase3_data
    { 'season_id' => season.id, 'swimmers' => [{ 'key' => swimmer_key, 'swimmer_id' => swimmer.id }],
      'badges' => [{ 'swimmer_key' => swimmer_key, 'team_key' => team_key, 'season_id' => season.id, 'swimmer_id' => swimmer.id,
                     'team_id' => team.id, 'category_type_id' => cat_m25.id, 'category_type_code' => 'M25', 'badge_id' => badge.id }] }
  end

  def phase4_data
    event = { 'key' => '100SL', 'session_order' => 1, 'meeting_event_id' => event100.id, 'event_type_id' => event100.event_type_id,
              'event_order' => event100.event_order, 'heat_type_id' => event100.heat_type_id }
    { 'sessions' => [{ 'session_order' => 1, 'events' => [event] }] }
  end

  def program_entry(category_code, gender_code: 'M')
    { 'session_order' => 1, 'event_key' => '100SL', 'event_code' => '100SL', 'category_code' => category_code,
      'gender_code' => gender_code, 'relay' => false }
  end

  def sql = committer.sql_log.join("\n")

  describe '(a) a no-time row in the wrong category' do
    it 'is moved to the program of the staged row (no duplicate), its laps following it', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 0, laps: [[50, 15]], disqualified: true)
      stage_result('1-100SL-M30-M', seconds: 0, disqualified: true, laps: [[50, 15]])
      candidate = current_snapshot['candidates'].sole
      expect(candidate).to include('id' => old_mir.id, 'target_state' => 'target_unbound', 'action' => 'correct')
      write_phase_files!(programs: [program_entry('M30')])

      expect { committer.commit_all }.not_to change(mirs_of_swimmer, :count)

      expect(committer.stats[:errors]).to be_empty
      expect(old_mir.reload.meeting_program_id).to eq(program_for(cat_m30).id)
      expect(laps_of(old_mir).pluck(:meeting_program_id, :length_in_meters)).to eq([[program_for(cat_m30).id, 50]])
      expect(committer.stats).to include(mirs_reassigned: 1, mirs_created: 0)
    end
  end

  describe '(b) a result of the other gender' do
    it "is moved to the program of the staged row; the swimmer's gender is untouched", :aggregate_failures do
      program_f = create_program(cat_m25, gender: GogglesDb::GenderType.female)
      old_mir = existing_result(program_f, seconds: 31, laps: [[50, 15]])
      stage_result('1-100SL-M25-M', seconds: 31, laps: [[50, 15]])
      candidate = current_snapshot['candidates'].sole
      expect(candidate).to include('target_state' => 'target_unbound', 'action' => 'correct', 'review_required' => true)
      expect(candidate['review_reasons']).to include('gender_change')
      write_phase_files!(programs: [program_entry('M25')])

      expect { committer.commit_all }.not_to change(mirs_of_swimmer, :count)

      expect(committer.stats[:errors]).to be_empty
      expect(old_mir.reload.meeting_program_id).to eq(program_for(cat_m25).id)
      expect(swimmer.reload.gender_type_id).to eq(GogglesDb::GenderType.male.id)
      expect(laps_of(old_mir).pluck(:meeting_program_id)).to eq([program_for(cat_m25).id])
    end
  end

  describe '(c) the outcome of a bound result' do
    it 'turns a valid result into a disqualified one: time cleared, printed notes written', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 31)
      stage_result('1-100SL-M25-M', seconds: 0, rank: 0, bound_to: old_mir, meeting_program_id: program_m25.id, disqualified: true,
                                    notes: 'Partenza anticipata')
      write_phase_files!(programs: [program_entry('M25')])

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(old_mir.reload).to have_attributes(disqualified: true, minutes: 0, seconds: 0, hundredths: 0,
                                                disqualification_notes: 'Partenza anticipata')
      expect(sql).to include('`disqualified`=TRUE', "`disqualification_notes`='Partenza anticipata'")
    end

    it 'turns a disqualified result into a valid one: flag, code and notes cleared', :aggregate_failures do
      code = GogglesDb::DisqualificationCodeType.first
      old_mir = existing_result(program_m25, seconds: 0, disqualified: true, disqualification_code_type: code,
                                             disqualification_notes: 'Virata irregolare')
      stage_result('1-100SL-M25-M', seconds: 31, bound_to: old_mir, meeting_program_id: program_m25.id, disqualified: false)
      write_phase_files!(programs: [program_entry('M25')])

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(old_mir.reload).to have_attributes(disqualified: false, seconds: 31, disqualification_code_type_id: nil,
                                                disqualification_notes: nil)
      expect(sql).to include('`disqualified`=FALSE', '`disqualification_code_type_id`=NULL', '`disqualification_notes`=NULL')
    end
  end

  describe '(d) a snapshot stored before v5' do
    it 'is refused by the commit (nothing written) and rebuilt with the current defaults', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 0, disqualified: true)
      stage_result('1-100SL-M30-M', seconds: 0, disqualified: true)
      # (v4 defaults: a disqualified row was kept even with an unbound target)
      v4_candidates = current_snapshot['candidates'].map { |candidate| candidate.merge('action' => 'keep', 'merge' => false) }
      stored = overwrite_block({ 'version' => 4, 'candidates' => v4_candidates })
      write_phase_files!(programs: [program_entry('M30')], overwrite: stored)

      expect { committer.commit_all }.to raise_error(StandardError, /Outdated individual-result overwrite snapshot \(v4/)
        .and(not_change { old_mir.reload.attributes })
      expect(committer.sql_log.last).to eq('ROLLBACK;')

      rebuilt = DataFix::OverwriteMetadata.refresh_overwrite(overwrite: stored, meeting_id: meeting.id, import_rows: staged_rows)
      expect(rebuilt['snapshot']['version']).to eq(reconciler::SNAPSHOT_VERSION)
      expect(rebuilt['snapshot']['candidates'].sole).to include('id' => old_mir.id, 'action' => 'correct')
    end
  end

  describe '(e) the auto-verify of a staged row with a same-time result in another program' do
    it 'does not bind it, even in the same category (other gender): the overwrite reconciler pairs it instead', :aggregate_failures do
      old_mir = existing_result(create_program(cat_m25, gender: GogglesDb::GenderType.female), seconds: 31)
      row = stage_result('1-100SL-M25-M', seconds: 31, meeting_program_id: program_m25.id)
      write_phase_files!(programs: [program_entry('M25')])

      result = DataFix::ResultVerifier.new(source_path: src_path, season_id: season.id).verify_row(row)

      expect(result[:auto_fixed]).to be_falsey
      expect(result[:perfect_matches]).to be_empty
      expect(result[:category_corrections].pluck('id')).to eq([old_mir.id])
      expect(row.reload.meeting_individual_result_id).to be_nil
      expect(discover.sole).to include('id' => old_mir.id, 'target_state' => 'target_unbound', 'action' => 'correct')
    end

    it 'binds a perfect match of the same program by its ids only (rank, flags and points stay the source ones)', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 31, rank: 7, standard_points: 800)
      row = stage_result('1-100SL-M25-M', seconds: 31, meeting_program_id: program_m25.id, rank: 1, standard_points: 0)

      result = DataFix::ResultVerifier.new(source_path: src_path, season_id: season.id).verify_row(row)

      expect(result[:auto_fixed]).to be(true)
      expect(row.reload).to have_attributes(meeting_individual_result_id: old_mir.id, rank: 1, standard_points: 0)
    end
  end

  describe '(f) values the source does not carry' do
    it 'never zeroes a stored reaction time', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 31, reaction_time: 0.65)
      stage_result('1-100SL-M25-M', seconds: 30, bound_to: old_mir, meeting_program_id: program_m25.id, reaction_time: 0)
      write_phase_files!(programs: [program_entry('M25')])

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(old_mir.reload).to have_attributes(seconds: 30, reaction_time: BigDecimal('0.65'))
      expect(sql).not_to include('`reaction_time`')
    end
  end

  describe '(g) the laps of an updated result' do
    it 'sweeps the stored zero-time laps the source does not time and never writes an empty staged lap', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 31, laps: [[50, 15], [75, 0], [100, 0]])
      stage_result('1-100SL-M25-M', seconds: 31, bound_to: old_mir, meeting_program_id: program_m25.id, laps: [[50, 15], [75, 0]])
      write_phase_files!(programs: [program_entry('M25')])
      zero_lap_ids = laps_of(old_mir).where(length_in_meters: [75, 100]).pluck(:id)

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(laps_of(old_mir).pluck(:length_in_meters)).to eq([50])
      expect(committer.stats).to include(laps_swept: 2, laps_empty_skipped: 1)
      expect(sql).to include("DELETE FROM `laps` WHERE `id` IN (#{zero_lap_ids.join(', ')}) AND `meeting_individual_result_id` = #{old_mir.id}")
    end

    it 'sweeps nothing when correction mode is off', :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 31, laps: [[50, 15], [100, 0]])
      stage_result('1-100SL-M25-M', seconds: 31, bound_to: old_mir, meeting_program_id: program_m25.id, laps: [[50, 15]])
      write_phase_files!(programs: [program_entry('M25')], overwrite: overwrite_block(correction: false))

      committer.commit_all

      expect(laps_of(old_mir).pluck(:length_in_meters)).to eq([50, 100])
      expect(committer.stats[:laps_swept]).to eq(0)
    end
  end

  describe '(h) a program emptied by the corrections' do
    it 'is deleted with a guarded DELETE when nothing references it', :aggregate_failures do
      existing_result(program_m25, seconds: 31)
      stage_result('1-100SL-M30-M', seconds: 31)
      write_phase_files!(programs: [program_entry('M30')])

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(GogglesDb::MeetingProgram.unscoped.exists?(program_m25.id)).to be(false)
      expect(committer.stats[:programs_deleted]).to eq(1)
      expect(sql).to include(Import::Committers::ProgramSweeper.delete_sql(program_m25.id))
    end

    it 'is kept when a meeting entry still references it; the guarded DELETE replayed there deletes nothing', :aggregate_failures do
      existing_result(program_m25, seconds: 31)
      FactoryBot.create(:meeting_entry, meeting_program: program_m25, badge:, team:, team_affiliation: affiliation, swimmer:)
      stage_result('1-100SL-M30-M', seconds: 31)
      write_phase_files!(programs: [program_entry('M30')])

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(GogglesDb::MeetingProgram.unscoped.exists?(program_m25.id)).to be(true)
      expect(committer.stats[:programs_deleted]).to eq(0)
      expect(GogglesDb::MeetingProgram.connection.delete(Import::Committers::ProgramSweeper.delete_sql(program_m25.id))).to eq(0)
      expect(GogglesDb::MeetingProgram.unscoped.exists?(program_m25.id)).to be(true)
    end
  end

  describe 'a provable duplicate (same swimmer, event and time as the result bound in the staged program)' do
    let!(:duplicate) { existing_result(program_m25, seconds: 31, laps: [[50, 15]]) }
    let!(:kept_result) { existing_result(create_program(cat_m30), seconds: 31) }

    before(:each) { stage_result('1-100SL-M30-M', seconds: 31, bound_to: kept_result, meeting_program_id: kept_result.meeting_program_id) }

    it 'defaults to a deletion with merge, inert while purge mode is off', :aggregate_failures do
      expect(current_snapshot['candidates'].sole).to include('id' => duplicate.id, 'target_state' => 'target_bound',
                                                             'provable_duplicate' => true, 'action' => 'delete', 'merge' => true)
      write_phase_files!(programs: [program_entry('M30')])

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(GogglesDb::MeetingIndividualResult.unscoped.exists?(duplicate.id)).to be(true)
    end

    it 'is merged away with purge mode on, its emptied program deleted', :aggregate_failures do
      write_phase_files!(programs: [program_entry('M30')], overwrite: overwrite_block(purge: true))

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(GogglesDb::MeetingIndividualResult.unscoped.exists?(duplicate.id)).to be(false)
      expect(laps_of(kept_result).pluck(:length_in_meters)).to eq([50])
      expect(GogglesDb::MeetingProgram.unscoped.exists?(program_m25.id)).to be(false)
      expect(sql).to include("SET #{Import::Committers::ResultReferences::GUARD_VARIABLE} = (SELECT 1 UNION ALL SELECT 1 FROM DUAL WHERE")
    end

    it 'refuses the commit before any write when a record references the result to delete', :aggregate_failures do
      FactoryBot.create(:individual_record, meeting_individual_result: duplicate)
      write_phase_files!(programs: [program_entry('M30')], overwrite: overwrite_block(purge: true))

      expect { committer.commit_all }.to raise_error(StandardError, /result #{duplicate.id}: individual_records 1/)
        .and(not_change { duplicate.reload.attributes })
      expect(committer.sql_log.last).to eq('ROLLBACK;')
    end
  end

  describe 'the source kind' do
    it "clears a stored 'out of race' flag only for a PDF-extracted source", :aggregate_failures do
      old_mir = existing_result(program_m25, seconds: 31, out_of_race: true)
      stage_result('1-100SL-M25-M', seconds: 31, bound_to: old_mir, meeting_program_id: program_m25.id, out_of_race: false)
      write_phase_files!(programs: [program_entry('M25')], source_meta: { 'source' => 'pdf_profile' })

      committer.commit_all

      expect(committer.stats[:errors]).to be_empty
      expect(old_mir.reload.out_of_race).to be(false)
    end
  end
end
