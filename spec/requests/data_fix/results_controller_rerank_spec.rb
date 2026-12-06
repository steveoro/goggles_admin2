# frozen_string_literal: true

require 'rails_helper'

# 0.10.124: the Phase 5 rank step (Import::Phase5Steps::ProgramRanks) runs again after every operator action that
# changes which DB rows the staged rows carry (DataFix::ResultsController::RERANK_ACTIONS) and after a Step 5 GET that
# rebuilt the overwrite block; a duplicate confirmation copies only the ids of the existing row.
RSpec.describe DataFix::ResultsController do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:temp_dir) { Dir.mktmpdir }
  let(:source_path) { File.join(temp_dir, 'rerank_source.json') }
  let(:phase1_path) { source_path.sub('.json', '-phase1.json') }
  let(:phase5_path) { source_path.sub('.json', '-phase5.json') }
  let(:program_key) { '1-100SL-M25-M' }
  let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }
  let(:discovered) do
    [{ 'id' => 900, 'meeting_program_id' => 200, 'swimmer_id' => 1, 'team_id' => 2, 'session_order' => 1, 'event_code' => '100SL',
       'category_code' => 'M25', 'gender_code' => 'M', 'minutes' => 0, 'seconds' => 59, 'hundredths' => 0, 'review_required' => false,
       'review_reasons' => [], 'merge' => false, 'target_state' => 'target_unbound', 'merge_target_import_key' => "#{program_key}/SLOW",
       'action' => 'correct' }]
  end

  before(:each) do
    sign_in_admin(admin_user)
    season = GogglesDb::Season.first || FactoryBot.create(:season)
    File.write(source_path, JSON.generate('layoutType' => 4, 'events' => []))
    File.write(phase1_path, JSON.generate('data' => { 'id' => 4242, 'season_id' => season.id }))
    File.write(phase5_path, JSON.generate('name' => 'phase5', 'source_file' => File.basename(source_path), 'programs' => [
                                            { 'session_order' => 1, 'event_key' => '100SL', 'event_code' => '100SL', 'category_code' => 'M25',
                                              'gender_code' => 'M', 'relay' => false, 'result_count' => 3 }
                                          ]))
    allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: discovered))
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  # (printed ranks out of step with the times: the rank step recomputes them, the program having no DB results)
  def stage_stale_ranks!(**attributes)
    { 'FAST' => [57, 3], 'MID' => [58, 1], 'SLOW' => [59, 2] }.to_h do |name, (seconds, rank)|
      row = GogglesDb::DataImportMeetingIndividualResult.create!(
        import_key: "#{program_key}/#{name}", phase_file_path: source_path, meeting_program_key: program_key, minutes: 0, seconds:,
        hundredths: 0, rank:, **attributes
      )
      [name, row]
    end
  end

  def ranks_of(rows) = rows.transform_values { |row| row.reload.rank }
  def phase5_meta = JSON.parse(File.read(phase5_path))['_meta'].to_h
  def stored_actions = phase5_meta.dig('individual_result_overwrite', 'snapshot', 'candidates').to_h { |row| [row['id'], row['action']] }

  def store_current_block!(action: 'correct')
    payload = JSON.parse(File.read(phase5_path))
    payload['_meta'] = { 'individual_result_overwrite' => {
      'correction_enabled' => true, 'purge_enabled' => false,
      'snapshot' => { 'version' => reconciler::SNAPSHOT_VERSION, 'candidates' => discovered.map { |row| row.merge('action' => action) } }
    } }
    File.write(phase5_path, JSON.generate(payload))
  end

  describe 'GET review_results' do
    it 'ranks the programs again when it built the overwrite block, rendering the new ranks', :aggregate_failures do
      rows = stage_stale_ranks!

      get review_results_path(file_path: source_path, phase5_v2: 1, filter_issues: 0)

      expect(response).to be_successful
      expect(stored_actions).to eq(900 => 'correct')
      expect(ranks_of(rows)).to eq('FAST' => 1, 'MID' => 2, 'SLOW' => 3)
      expect(phase5_meta.dig('ranks', 'recomputed_count')).to eq(1)
      # (the program card lists the rows re-read after the rank step: rank, then the source name of a row without swimmer)
      card_rows = response.parsed_body.css('tr[id^="result-"][id$="-row"]').map { |row| row.css('td')[1..2].map { |cell| cell.text.strip } }
      expect(card_rows).to eq([%w[1 FAST], %w[2 MID], %w[3 SLOW]])
    end

    it 'leaves the ranks alone when the stored block is current (a plain review GET)', :aggregate_failures do
      store_current_block!
      rows = stage_stale_ranks!

      get review_results_path(file_path: source_path, phase5_v2: 1, filter_issues: 0)

      expect(response).to be_successful
      expect(ranks_of(rows)).to eq('FAST' => 3, 'MID' => 1, 'SLOW' => 2)
      expect(phase5_meta).not_to have_key('ranks')
    end
  end

  describe 'GET review_results with relays the build could not place' do
    it 'shows the relay build report card from _meta.populate, and none without it', :aggregate_failures do
      store_current_block!
      stage_stale_ranks!
      get review_results_path(file_path: source_path, phase5_v2: 1, filter_issues: 0)
      expect(response.parsed_body.at_css('#relay-build-report')).to be_nil

      payload = JSON.parse(File.read(phase5_path))
      payload['_meta']['populate'] = { 'relay_swimmer_conflicts' => [{ 'meeting_relay_result_id' => 77, 'relay_order' => 2, 'mrs_ids' => [5, 6] }] }
      File.write(phase5_path, JSON.generate(payload))
      get review_results_path(file_path: source_path, phase5_v2: 1, filter_issues: 0)
      expect(response.parsed_body.at_css('#relay-build-conflicts').text).to include('#77', '#5, #6')
    end
  end

  describe 'the overwrite actions' do
    it 'POST toggle_individual_result_overwrite ranks again, the edit marker kept', :aggregate_failures do
      rows = stage_stale_ranks!

      post toggle_individual_result_overwrite_path(file_path: source_path, mode: 'purge', enabled: '1')

      expect(response).to redirect_to(review_results_path(file_path: source_path, phase5_v2: 1))
      expect(ranks_of(rows)).to eq('FAST' => 1, 'MID' => 2, 'SLOW' => 3)
      expect(phase5_meta).to include('ranks', 'operator_edit')
      expect(phase5_meta.dig('individual_result_overwrite', 'purge_enabled')).to be true
    end

    {
      'update_individual_result_overwrite_candidate' => { candidate_id: 900, candidate_action: 'keep' },
      'update_individual_result_merge_candidate' => { candidate_id: 900, merge: '0' },
      'bulk_update_individual_result_overwrite' => { operation: 'clear_all_deletions' }
    }.each do |action, params|
      it "POST #{action} ranks again after a saved change" do
        store_current_block!
        rows = stage_stale_ranks!

        post public_send(:"#{action}_path", file_path: source_path, **params)

        expect(response.parsed_body).to include('success' => true)
        expect(ranks_of(rows)).to eq('FAST' => 1, 'MID' => 2, 'SLOW' => 3)
      end
    end

    it 'leaves the ranks alone after a refused change (422) or while a build holds the lease (409)', :aggregate_failures do
      store_current_block!
      rows = stage_stale_ranks!

      post update_individual_result_overwrite_candidate_path(file_path: source_path, candidate_id: 900, candidate_action: 'explode')
      expect(response).to have_http_status(:unprocessable_content)

      Ops::PipelineSource.for_path!(source_path).acquire_lease!('job:abc', ttl: 10.minutes)
      post update_individual_result_overwrite_candidate_path(file_path: source_path, candidate_id: 900, candidate_action: 'keep')
      expect(response).to have_http_status(:conflict)

      expect(ranks_of(rows)).to eq('FAST' => 3, 'MID' => 1, 'SLOW' => 2)
      expect(phase5_meta).not_to have_key('ranks')
    end

    it 'never fails the action when the lease is taken between the save and the rank step (ranks left for the verdict)' do
      store_current_block!
      rows = stage_stale_ranks!
      allow(Import::Phase5Steps::ProgramRanks).to receive(:refresh!).and_raise(DataFix::Pipeline::LeaseBusyError)

      post update_individual_result_overwrite_candidate_path(file_path: source_path, candidate_id: 900, candidate_action: 'keep')

      expect(response.parsed_body).to include('success' => true, 'action' => 'keep')
      expect(ranks_of(rows)).to eq('FAST' => 3, 'MID' => 1, 'SLOW' => 2)
    end
  end

  describe 'the verification endpoints' do
    let(:verifier) { instance_double(DataFix::ResultVerifier) }

    before(:each) { allow(DataFix::ResultVerifier).to receive(:new).and_return(verifier) }

    it 'GET verify_result ranks again only when it bound the row (auto-fix)', :aggregate_failures do
      rows = stage_stale_ranks!
      allow(verifier).to receive(:verify_row).and_return({ auto_fixed: false, match_type: 'none' })

      get data_fix_verify_result_path(import_key: "#{program_key}/FAST", file_path: source_path)
      expect(response).to be_successful
      expect(ranks_of(rows)).to eq('FAST' => 3, 'MID' => 1, 'SLOW' => 2)

      allow(verifier).to receive(:verify_row).and_return({ auto_fixed: true, match_type: 'perfect' })
      get data_fix_verify_result_path(import_key: "#{program_key}/FAST", file_path: source_path)
      expect(ranks_of(rows)).to eq('FAST' => 1, 'MID' => 2, 'SLOW' => 3)
    end

    it 'POST verify_all_results ranks again' do
      rows = stage_stale_ranks!
      allow(verifier).to receive(:verify_all!).and_return({ 'checked' => 3, 'verified' => 1, 'partial' => [] })

      post data_fix_verify_all_results_path(file_path: source_path)

      expect(flash[:notice]).to be_present
      expect(ranks_of(rows)).to eq('FAST' => 1, 'MID' => 2, 'SLOW' => 3)
    end
  end

  describe 'PATCH confirm_result_duplicate' do
    let(:meeting) { FactoryBot.create(:meeting) }
    let(:program) { health_individual_program(meeting) }
    let(:existing) do
      FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 1, seconds: 2, hundredths: 3, rank: 9,
                                                    disqualified: false, out_of_race: false)
    end

    it 'copies only the ids of the existing result (timing, rank and flags stay the source ones) and ranks again', :aggregate_failures do
      rows = stage_stale_ranks!(meeting_program_id: program.id)

      patch data_fix_confirm_result_duplicate_path(import_key: "#{program_key}/FAST", existing_id: existing.id, mode: 'overwrite',
                                                   file_path: source_path)

      expect(response.parsed_body).to include('success' => true, 'existing_id' => existing.id, 'mode' => 'overwrite')
      bound = rows['FAST'].reload
      expect(bound).to have_attributes(meeting_individual_result_id: existing.id, meeting_program_id: program.id, swimmer_id: existing.swimmer_id,
                                       team_id: existing.team_id, badge_id: existing.badge_id, minutes: 0, seconds: 57, hundredths: 0,
                                       disqualified: false)
      expect(ranks_of(rows)).to eq('FAST' => 1, 'MID' => 2, 'SLOW' => 3)
    end

    it 'refuses an existing result of another program, binding nothing' do
      rows = stage_stale_ranks!(meeting_program_id: health_individual_program(meeting).id)

      patch data_fix_confirm_result_duplicate_path(import_key: "#{program_key}/FAST", existing_id: existing.id, file_path: source_path)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to eq(I18n.t('data_import.data_fix.duplicate_wrong_program_rejected'))
      expect(rows['FAST'].reload.meeting_individual_result_id).to be_nil
    end

    it 'is refused while a prepare job holds the lease of the source, binding nothing' do
      rows = stage_stale_ranks!(meeting_program_id: program.id)
      Ops::PipelineSource.for_path!(source_path).acquire_lease!('job:abc', ttl: 10.minutes)

      patch data_fix_confirm_result_duplicate_path(import_key: "#{program_key}/FAST", existing_id: existing.id, file_path: source_path)

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body['error']).to eq(I18n.t('pipeline_automation.review.edit_refused'))
      expect(rows['FAST'].reload.meeting_individual_result_id).to be_nil
    end

    context 'with a relay' do
      let(:existing_relay) { health_add_mrr(meeting) }

      def stage_relay!(program_id)
        GogglesDb::DataImportMeetingRelayResult.create!(
          import_key: '1-S4X50SL-M120-X/ZZ Team-1', phase_file_path: source_path, meeting_program_key: '1-S4X50SL-M120-X',
          meeting_program_id: program_id, team_key: 'ZZ Team', minutes: 1, seconds: 59, hundredths: 0, rank: 4
        )
      end

      it 'copies only the program, team and affiliation ids of the existing relay', :aggregate_failures do
        staged = stage_relay!(existing_relay.meeting_program_id)

        patch data_fix_confirm_result_duplicate_path(import_key: staged.import_key, existing_id: existing_relay.id, result_type: 'relay',
                                                     file_path: source_path)

        expect(response.parsed_body).to include('success' => true)
        expect(staged.reload).to have_attributes(meeting_relay_result_id: existing_relay.id, team_id: existing_relay.team_id,
                                                 team_affiliation_id: existing_relay.team_affiliation_id, minutes: 1, seconds: 59)
      end

      it 'refuses a relay of another program with a clear message, binding nothing', :aggregate_failures do
        other_program = health_add_mrr(meeting).meeting_program_id
        staged = stage_relay!(other_program)

        patch data_fix_confirm_result_duplicate_path(import_key: staged.import_key, existing_id: existing_relay.id, result_type: 'relay',
                                                     file_path: source_path)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body['error']).to eq(I18n.t('data_import.data_fix.relay_duplicate_wrong_program_rejected'))
        expect(staged.reload).to have_attributes(meeting_relay_result_id: nil, team_id: nil)
      end
    end
  end
end
