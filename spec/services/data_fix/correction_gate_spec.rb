# frozen_string_literal: true

require 'rails_helper'

# The correction gate of a re-import from a result PDF (plan phase E): the commit plan of the staged rows against the
# independent report of PdfResults::DbComparison. Meeting and LT4: DbComparisonFixture / DbComparisonLt4; staging:
# CorrectionGateFixture (one row bound to each DB result, verdict stubbed clean unless said otherwise).
RSpec.describe DataFix::CorrectionGate do
  include ActiveSupport::Testing::TimeHelpers
  include CorrectionGateFixture

  let!(:fixture) { build_comparison_meeting }
  let(:meeting) { fixture[:meeting] }
  let(:lt4) { comparison_lt4 }

  after(:each) { cleanup_gate_source! }

  def gate(verdict: 'clean', **options) = described_class.new(pipeline: gate_pipeline(verdict:), **options).call

  def check(result, key) = result.checks.find { |entry| entry['key'] == key }

  def failed_keys(result) = result.failed_checks.pluck('key')

  def problems(result, key) = check(result, key)['rows'].pluck('problem')

  def mir(key) = fixture[:mirs].fetch(key)

  def program_key_of(key, category: nil, gender: nil)
    program = mir(key).meeting_program
    gate_program_key(program.event_type.code, category || program.category_type.code, gender || program.gender_type.code)
  end

  describe 'a re-import agreeing with the DB' do
    subject(:result) do
      prepare_gate_source!(lt4:)
      gate
    end

    it 'passes every check, in order', :aggregate_failures do
      expect(result.status).to eq('pass')
      expect(result.checks.pluck('key')).to eq(described_class::CHECKS)
      expect(result.checks).to all(include('passed' => true, 'count' => 0, 'rows' => []))
      expect(result.meeting_id).to eq(meeting.id)
    end

    it 'expects every result updated in place, nothing created, moved or deleted', :aggregate_failures do
      expect(result.outcome['individual']).to include('updated' => 7, 'changed' => 0, 'moved' => 0, 'created' => 0, 'deleted' => 0,
                                                      'untouched' => 0, 'laps_added' => 0)
      expect(result.outcome['relays']).to include('updated' => 1, 'created' => 0, 'deleted' => 0, 'relay_swimmers_added' => 0,
                                                  'relay_laps_added' => 0)
      expect(result.outcome['entities']).to eq('new_teams' => 0, 'new_affiliations' => 0, 'new_swimmers' => 0, 'new_badges' => 0,
                                               'badge_team_changes' => 0)
    end

    it 'never writes to the DB' do
      result # (the fixture first)
      statements = primary_db_statements { gate }
      expect(statements.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
    end
  end

  describe 'a re-import correcting the DB: a category move, a gender move, a created row and added laps' do
    subject(:result) do
      prepare_gate_source!(lt4:)
      # rossi: staged in M50, unbound; the overwrite reconciler corrects the M45 row in place
      staged_row(:rossi).destroy!
      stage_individual(:rossi, program_key: program_key_of(:rossi, category: 'M50'), time: 6230)
      # bianchi: bound, staged in the female program; one lap more than the DB
      staged_row(:bianchi).update!(meeting_program_key: program_key_of(:bianchi, gender: 'F'))
      stage_lap(staged_row(:bianchi), 50, 3050)
      # BLU: a new swimmer, only in the PDF, with a lap
      stage_lap(stage_individual(blu_key, program_key: gate_program_key('100SL', 'M55', 'M'), time: 8000), 50, 3800)
      phase3 = gate_phase3.tap { |data| data['swimmers'] << { 'key' => blu_key, 'swimmer_id' => nil } }
      rows = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: gate_source_path).to_a
      snapshot = reconciler.snapshot(reconciler.new(meeting_id: meeting.id, import_rows: rows).discover)
      write_gate_phase_files!(phase_data: { 3 => phase3 }, overwrite: { 'correction_enabled' => true, 'purge_enabled' => false, 'snapshot' => snapshot })
      gate
    end

    let(:blu_key) { 'M|BLU|MARCO|1970|NUOTO CLUB ALFA' }
    let(:lt4) do
      comparison_lt4.tap do |data|
        lt4_row(data, :rossi)['category'] = 'M50'
        bianchi = lt4_row(data, :bianchi)
        bianchi['gender'] = 'F'
        data['swimmers'][blu_key] = { 'lastName' => 'BLU', 'firstName' => 'MARCO', 'year' => 1970, 'gender' => 'M', 'team' => 'NUOTO CLUB ALFA' }
        data['events'].first['results'] << { 'ranking' => 1, 'swimmer' => blu_key, 'team' => 'NUOTO CLUB ALFA', 'category' => 'M55',
                                             'timing' => "1'20.00", 'disqualified' => false }
      end
    end
    let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }

    it 'passes' do
      expect(result.failed_checks).to eq([])
      expect(result).to be_pass
    end

    it 'expects the moves by reason, the created row, the new swimmer and the laps added', :aggregate_failures do
      expect(result.outcome['individual']).to include('updated' => 7, 'moved' => 2, 'moved_by' => { 'category' => 1, 'gender' => 1 },
                                                      'created' => 1, 'deleted' => 0, 'untouched' => 0, 'laps_added' => 2)
      expect(result.outcome['individual']['by_field']).to include('program' => 2)
      expect(result.outcome['entities']).to include('new_swimmers' => 1, 'new_badges' => 0)
    end
  end

  describe 'each check failing for its reason' do
    before(:each) { prepare_gate_source!(lt4:) }

    it "'meeting': the Phase 1 meeting is another one" do
      write_gate_phase_files!(phase_data: { 1 => gate_phase1.merge('id' => FactoryBot.create(:meeting).id) })
      result = gate(meeting_id: meeting.id)
      expect(failed_keys(result)).to eq(['meeting'])
      expect(problems(result, 'meeting')).to eq(['meeting_mismatch'])
    end

    it "'verdict': a blocked Phase 5 verdict" do
      result = gate(verdict: 'blocked')
      expect(failed_keys(result)).to eq(['verdict'])
      expect(problems(result, 'verdict')).to eq(['verdict_blocked'])
    end

    it "'overwrite_plan': a snapshot the commit would refuse" do
      write_gate_phase_files!(overwrite: { 'correction_enabled' => true, 'snapshot' => { 'candidates' => 'none' } })
      result = gate
      expect(failed_keys(result)).to eq(['overwrite_plan'])
      expect(check(result,
                   'overwrite_plan')['rows'].sole).to include('problem' => 'overwrite_plan_refused', 'detail' => 'Invalid individual-result overwrite snapshot')
    end

    it "'individual_targets': a paired DB row no staged row targets (and the row created instead)", :aggregate_failures do
      staged_row(:rossi).update!(meeting_individual_result_id: nil)
      result = gate
      expect(failed_keys(result)).to eq(%w[individual_targets individual_creates])
      expect(check(result, 'individual_targets')['rows'].sole).to include('problem' => 'untargeted', 'id' => mir(:rossi).id,
                                                                          'name' => 'ROSSI MARIO 1980', 'source_time' => "1'02.30")
      expect(problems(result, 'individual_creates')).to eq(['created_not_in_pdf'])
    end

    it "'individual_targets': a DB row targeted twice, a staged time other than the PDF's", :aggregate_failures do
      stage_individual(:rossi, program_key: program_key_of(:rossi), time: 6230, bound_to: mir(:rossi), import_key: 'rossi-bis')
      staged_row(:bianchi).update!(seconds: 4)
      result = gate
      expect(failed_keys(result)).to eq(['individual_targets'])
      expect(problems(result, 'individual_targets')).to contain_exactly('targeted_twice', 'time_mismatch')
      expect(check(result, 'individual_targets')['rows'].find { |row| row['problem'] == 'time_mismatch' })
        .to include('id' => mir(:bianchi).id, 'source_time' => "1'03.00", 'db_time' => "1'03.00", 'detail' => "1'04.00")
    end

    it "'individual_creates': a row only in the PDF the commit does not create" do
      lt4['swimmers']['M|BLU|MARCO|1970|NUOTO CLUB ALFA'] = { 'lastName' => 'BLU', 'firstName' => 'MARCO', 'year' => 1970 }
      lt4['events'].first['results'] << { 'ranking' => 1, 'swimmer' => 'M|BLU|MARCO|1970|NUOTO CLUB ALFA', 'team' => 'NUOTO CLUB ALFA',
                                          'category' => 'M55', 'timing' => "1'20.00", 'disqualified' => false }
      prepare_gate_source!(lt4:, stage: false)
      result = gate
      expect(failed_keys(result)).to eq(['individual_creates'])
      expect(check(result, 'individual_creates')['rows'].sole).to include('problem' => 'not_created', 'name' => 'BLU MARCO 1970', 'source_time' => "1'20.00")
    end

    it "'individual_untouched': a staged row bound to a DB row only in the DB" do
      lt4['events'].first['results'].delete(lt4_row(lt4, :bianchi))
      prepare_gate_source!(lt4:, stage: false)
      result = gate
      expect(failed_keys(result)).to eq(['individual_untouched'])
      expect(check(result, 'individual_untouched')['rows'].sole).to include('problem' => 'touched_only_db', 'id' => mir(:bianchi).id)
    end

    it "'individual_moves': a move the report does not show, a difference not moved, a move to another session", :aggregate_failures do
      staged_row(:rossi).update!(meeting_program_key: program_key_of(:rossi, category: 'M50'))
      lt4_row(lt4, :gialli)['category'] = 'M45'
      prepare_gate_source!(lt4:, stage: false)
      session_key = program_key_of(:verdi_alfa).sub(/\A\d+/, (fixture_session_order + 1).to_s)
      staged_row(:verdi_alfa).update!(meeting_program_key: session_key)
      result = gate
      expect(failed_keys(result)).to eq(['individual_moves'])
      expect(check(result, 'individual_moves')['rows'].to_h { |row| [row['id'], row['problem']] })
        .to eq(mir(:rossi).id => 'moved_without_difference', mir(:gialli).id => 'difference_not_moved', mir(:verdi_alfa).id => 'session_move')
    end

    it "'individual_teams': a bound row staged for another team" do
      staged_row(:rossi).update!(team_id: gate_team('BETA').id)
      result = gate
      expect(failed_keys(result)).to eq(['individual_teams'])
      expect(check(result, 'individual_teams')['rows'].sole).to include('problem' => 'team_change', 'id' => mir(:rossi).id)
    end

    it "'relay_targets' and 'relay_creates': the relay staged as a new one" do
      GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: gate_source_path).find_each { |row| row.update!(meeting_relay_result_id: nil) }
      result = gate
      expect(failed_keys(result)).to eq(%w[relay_targets relay_creates])
      expect(check(result, 'relay_targets')['rows'].sole).to include('problem' => 'untargeted', 'id' => fixture[:mrr].id, 'event' => '4X50SL')
    end

    it "'new_teams': a Phase 2 team without id" do
      phase2 = gate_phase2.tap { |data| data['teams'] << { 'key' => 'NUOTO CLUB GAMMA', 'name' => 'NUOTO CLUB GAMMA', 'team_id' => nil } }
      write_gate_phase_files!(phase_data: { 2 => phase2 })
      result = gate
      expect(failed_keys(result)).to eq(['new_teams'])
      expect(problems(result, 'new_teams')).to eq(['new_team'])
    end

    # (F5, review of 0.20.36) a key that is one team with a bound key creates nothing
    it "'new_teams': not for a key that is one team with a bound key (DataFix::TeamAliases)" do
      bound = gate_phase2['teams'].first['key']
      phase2 = gate_phase2.tap do |data|
        data['teams'] << { 'key' => "#{bound} SSD", 'name' => "#{bound} SSD", 'team_id' => nil, 'alias_of' => bound }
        data['team_affiliations'] << { 'team_key' => "#{bound} SSD", 'season_id' => meeting.season_id, 'team_id' => nil, 'team_affiliation_id' => nil }
      end
      write_gate_phase_files!(phase_data: { 2 => phase2 })
      result = gate
      expect(failed_keys(result)).not_to include('new_teams')
      expect(result.outcome['entities']).to include('new_teams' => 0, 'new_affiliations' => 0)
    end

    it "'badge_moves': a swimmer badged on another team of the season" do
      rossi = gate_swimmer(:rossi)
      phase3 = gate_phase3.tap do |data|
        data['badges'] << { 'swimmer_key' => gate_swimmer_key(:rossi), 'team_key' => 'NUOTO CLUB BETA', 'season_id' => meeting.season_id,
                            'swimmer_id' => rossi.id, 'team_id' => gate_team('BETA').id, 'badge_id' => nil }
      end
      write_gate_phase_files!(phase_data: { 3 => phase3 })
      result = gate
      expect(failed_keys(result)).to eq(['badge_moves'])
      expect(problems(result, 'badge_moves').sole).to match(/\Abadge_team_(move|create)\z/)
      expect(result.outcome['entities']).to include('badge_team_changes' => 1, 'new_badges' => 0)
    end

    it "'new_swimmers': a swimmer of a paired row created" do
      phase3 = gate_phase3.tap { |data| data['swimmers'].find { |row| row['key'] == gate_swimmer_key(:rossi) }['swimmer_id'] = nil }
      write_gate_phase_files!(phase_data: { 3 => phase3 })
      result = gate
      expect(failed_keys(result)).to eq(['new_swimmers'])
      expect(check(result, 'new_swimmers')['rows'].sole).to include('problem' => 'new_swimmer', 'name' => gate_swimmer_key(:rossi))
    end
  end

  describe 'not applicable' do
    it 'for a source that is not a PDF extraction' do
      prepare_gate_source!(lt4:, source: 'crawler')
      expect(gate).to have_attributes(status: 'not_applicable', reason: 'not_pdf_source')
    end

    it 'for a source without its phase files' do
      prepare_gate_source!(lt4:)
      File.delete(gate_phase_path(5))
      expect(gate).to have_attributes(status: 'not_applicable', reason: 'not_prepared')
    end

    it 'for a new meeting' do
      prepare_gate_source!(lt4:, stage: false)
      write_gate_phase_files!(phase_data: { 1 => gate_phase1.merge('id' => nil) })
      expect(gate).to have_attributes(status: 'not_applicable', reason: 'new_meeting')
    end

    it 'for a meeting with no result' do
      prepare_gate_source!(lt4:, stage: false)
      empty = FactoryBot.create(:meeting)
      write_gate_phase_files!(phase_data: { 1 => gate_phase1.merge('id' => empty.id) })
      expect(gate).to have_attributes(status: 'not_applicable', reason: 'no_results', applicable?: false)
    end
  end

  describe 'an error while checking' do
    it 'makes a failed gate naming it, never an exception' do
      prepare_gate_source!(lt4:)
      comparison = class_double(PdfResults::DbComparison)
      allow(comparison).to receive(:call).and_raise(PdfResults::DbComparison::Error, 'meeting 1 not found')
      result = described_class.new(pipeline: gate_pipeline, comparison:).call
      expect(result).to have_attributes(status: 'fail', reason: /meeting 1 not found/)
      expect(failed_keys(result)).to eq(['report'])
    end
  end

  describe '.cached' do
    before(:each) { prepare_gate_source!(lt4:) }

    it 'reuses the stored result while the inputs do not change, and recomputes it after a staging change', :aggregate_failures do
      pipeline = gate_pipeline
      first = described_class.cached(pipeline:)
      expect(first).to be_pass
      allow(PdfResults::DbComparison).to receive(:call).and_call_original
      expect(described_class.cached(pipeline:).to_h).to eq(first.to_h)
      expect(PdfResults::DbComparison).not_to have_received(:call)

      travel(1.second) { staged_row(:rossi).update!(seconds: 9) }
      expect(described_class.cached(pipeline:)).not_to be_pass
    end

    it 'never caches a gate that does not apply' do
      prepare_gate_source!(lt4:, source: 'crawler', stage: false)
      expect(described_class.cached(pipeline: gate_pipeline)).to have_attributes(status: 'not_applicable')
      expect(Ops::Snapshot.read(described_class::Cache.key(gate_source_path))).to be_nil
    end
  end
end
