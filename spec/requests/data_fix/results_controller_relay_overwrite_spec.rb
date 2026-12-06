# frozen_string_literal: true

require 'rails_helper'

# Step 5 "Stored relays to correct" (the relay block of the re-import reconciliation, _meta.relay_result_overwrite):
# the section of the page and the overwrite endpoints with kind=relay (DataFix::ResultsController).
RSpec.describe DataFix::ResultsController do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:temp_dir) { Dir.mktmpdir }
  let(:source_path) { File.join(temp_dir, 'relay_review_source.json') }
  let(:phase1_path) { source_path.sub('.json', '-phase1.json') }
  let(:phase5_path) { source_path.sub('.json', '-phase5.json') }
  let(:relay_key) { DataFix::OverwriteMetadata::RELAY_META_KEY }
  let(:reconciler) { DataFix::RelayResultOverwriteReconciler }
  let(:base_candidate) do
    { 'meeting_program_id' => 200, 'team_id' => 2, 'session_order' => 1, 'event_code' => 'S4X50SL', 'category_code' => '160-199',
      'gender_code' => 'F', 'meeting_program_key' => '1-S4X50SL-160-199-F', 'minutes' => 2, 'seconds' => 53, 'hundredths' => 55,
      'timing' => "2'53\"55", 'swimmer_count' => 4, 'team_name' => 'Spec Team', 'review_required' => false, 'review_reasons' => [],
      'merge' => false, 'merge_available' => false, 'provable_duplicate' => false }
  end
  let(:discovered) do
    [base_candidate.merge('id' => 700, 'target_state' => 'target_unbound', 'action' => 'correct', 'merge_available' => true,
                          'merge_target_program_key' => '1-S4X50SL-120-159-F', 'merge_target_timing' => "2'53\"55",
                          'merge_target_swimmer_count' => 4, 'pairing_step' => 'time', 'review_required' => true,
                          'review_reasons' => ['category_widening']),
     base_candidate.merge('id' => 701, 'target_state' => 'target_conflict', 'action' => 'keep', 'review_required' => true,
                          'review_reasons' => ['multiple_imported_targets'], 'open_import_keys' => %w[a b], 'same_time_import_keys' => %w[a b]),
     base_candidate.merge('id' => 702, 'meeting_program_id' => 201, 'target_state' => 'target_bound', 'action' => 'delete', 'merge' => true,
                          'merge_available' => true, 'merge_target_program_key' => '1-S4X50SL-160-199-F', 'merge_target_timing' => "2'53\"55",
                          'merge_target_swimmer_count' => 4, 'pairing_step' => 'time', 'provable_duplicate' => true)]
  end

  before(:each) do
    sign_in_admin(admin_user)
    season = GogglesDb::Season.first || FactoryBot.create(:season)
    File.write(source_path, JSON.generate('layoutType' => 4, 'events' => []))
    File.write(phase1_path, JSON.generate('data' => { 'id' => 4242, 'season_id' => season.id }))
    File.write(phase5_path, JSON.generate('name' => 'phase5', 'source_file' => File.basename(source_path), 'programs' => []))
    # (a staged relay: the source carries results, so Step 5 keeps its overwrite blocks)
    GogglesDb::DataImportMeetingRelayResult.create!(import_key: '1-S4X50SL-160-199-F/Spec Team/2:53.55', phase_file_path: source_path,
                                                    meeting_program_key: '1-S4X50SL-160-199-F', minutes: 2, seconds: 53, hundredths: 55)
    allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: discovered))
    allow(DataFix::IndividualResultOverwriteReconciler).to receive(:new)
      .and_return(instance_double(DataFix::IndividualResultOverwriteReconciler, discover: []))
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  def store_block!(candidates = discovered, correction: true, purge: false)
    payload = JSON.parse(File.read(phase5_path))
    payload['_meta'] = (payload['_meta'] || {}).merge(
      relay_key => { 'correction_enabled' => correction, 'purge_enabled' => purge,
                     'snapshot' => { 'version' => reconciler::SNAPSHOT_VERSION, 'candidates' => candidates } }
    )
    File.write(phase5_path, JSON.generate(payload))
  end

  def stored_block = JSON.parse(File.read(phase5_path)).dig('_meta', relay_key)
  def stored_actions = stored_block.dig('snapshot', 'candidates').to_h { |row| [row['id'], row['action']] }
  def hold_lease_elsewhere! = Ops::PipelineSource.for_path!(source_path).acquire_lease!('job:abc', ttl: 10.minutes)

  def step5_page
    get review_results_path(file_path: source_path, phase5_v2: 1, filter_issues: 0)
    response.parsed_body
  end

  describe 'GET review_results' do
    it 'builds a missing relay block from the discovery, writing only that block', :aggregate_failures do
      page = step5_page

      expect(response).to be_successful
      expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => false)
      expect(stored_actions).to eq(700 => 'correct', 701 => 'keep', 702 => 'delete')
      expect(page.at_css('#relay-overwrite-section')).to be_present
    end

    it 'shows one row per stored relay with its action, target and review reasons', :aggregate_failures do
      store_block!
      page = step5_page

      expect(page.css('#relay-overwrite-section tr[data-candidate-id]').pluck('data-candidate-id')).to eq(%w[700 701 702])
      moved = page.at_css('tr#relay-overwrite-candidate-700')
      expect(moved.at_css('select option[value="correct"]')['selected']).not_to be_nil
      expect(moved.text).to include('1-S4X50SL-120-159-F', I18n.t('data_import.data_fix.overwrite_review_reasons.category_widening'))
      conflict = page.at_css('tr#relay-overwrite-candidate-701')
      expect(conflict.at_css('select option[value="correct"]')['disabled']).not_to be_nil
      expect(conflict.at_css('select option[value="delete"]')['disabled']).not_to be_nil
      duplicate = page.at_css('tr#relay-overwrite-candidate-702')
      expect(duplicate.at_css('input[data-data-fix-overwrite-target="merge"]')['checked']).not_to be_nil
    end

    it 'posts the two switches with kind=relay and drives a second instance of the overwrite controller', :aggregate_failures do
      store_block!(purge: true)
      page = step5_page
      section = page.at_css('#relay-overwrite-section')

      expect(section['data-controller']).to eq('data-fix-overwrite')
      expect(section['data-data-fix-overwrite-kind-value']).to eq('relay')
      expect(section['data-data-fix-overwrite-purge-enabled-value']).not_to be_nil
      expect(section['data-data-fix-overwrite-correction-enabled-value']).not_to be_nil
      forms = page.css("#relay-overwrite-section form[action='#{toggle_individual_result_overwrite_path}']")
      expect(forms.map { |form| form.at_css('input[name="mode"]')['value'] }).to eq(%w[correction purge])
      expect(forms.map { |form| form.at_css('input[name="kind"]')['value'] }.uniq).to eq(['relay'])
    end

    it 'leaves the section out when the relay block has no candidates' do
      store_block!([])

      expect(step5_page.at_css('#relay-overwrite-section')).to be_nil
    end
  end

  describe 'POST toggle_individual_result_overwrite with kind=relay' do
    it 'sets the switch of the relay block only, keeping the operator choices', :aggregate_failures do
      store_block!(discovered.map { |row| row['id'] == 701 ? row : row.merge('action' => 'keep') }, correction: false)

      post toggle_individual_result_overwrite_path(file_path: source_path, kind: 'relay', mode: 'correction', enabled: '1')

      expect(response).to redirect_to(review_results_path(file_path: source_path, phase5_v2: 1))
      expect(flash[:notice]).to eq(I18n.t('data_import.data_fix.relay_result_correction_enabled', count: 3))
      expect(stored_block).to include('correction_enabled' => true, 'purge_enabled' => false)
      expect(JSON.parse(File.read(phase5_path))['_meta']).not_to have_key('individual_result_overwrite')
    end

    it 'switches purge on and runs the rank step again', :aggregate_failures do
      allow(Import::Phase5Steps::ProgramRanks).to receive(:refresh!)

      post toggle_individual_result_overwrite_path(file_path: source_path, kind: 'relay', mode: 'purge', enabled: '1')

      expect(stored_block).to include('purge_enabled' => true)
      expect(Import::Phase5Steps::ProgramRanks).to have_received(:refresh!)
    end

    it 'is refused while a build holds the lease' do
      hold_lease_elsewhere!

      post toggle_individual_result_overwrite_path(file_path: source_path, kind: 'relay', mode: 'purge', enabled: '1')

      expect(JSON.parse(File.read(phase5_path))['_meta']).to be_nil
    end

    it 'marks Phase 5 as edited by the operator' do
      post toggle_individual_result_overwrite_path(file_path: source_path, kind: 'relay', mode: 'purge', enabled: '1')

      expect(DataFix::Pipeline.for(source_path, progress: Import::Progress::Null.new)).to be_edited(5)
    end
  end

  describe 'the JSON endpoints with kind=relay' do
    before(:each) { store_block! }

    it 'stores the action of a candidate in the relay block', :aggregate_failures do
      post update_individual_result_overwrite_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 700, candidate_action: 'keep')

      expect(response.parsed_body).to include('success' => true, 'action' => 'keep', 'candidate_id' => 700, 'correct_count' => 0, 'keep_count' => 2)
      expect(stored_actions).to eq(700 => 'keep', 701 => 'keep', 702 => 'delete')
    end

    it 'refuses a correction of a candidate whose imported relay is not free', :aggregate_failures do
      post update_individual_result_overwrite_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 701, candidate_action: 'correct')

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body['error']).to include('Cannot correct')
      expect(stored_actions[701]).to eq('keep')
    end

    it 'refuses the deletion of a conflicted candidate, an unknown action and an unknown candidate', :aggregate_failures do
      post update_individual_result_overwrite_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 701, candidate_action: 'delete')
      expect(response).to have_http_status(:unprocessable_content)
      post update_individual_result_overwrite_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 700, candidate_action: 'erase')
      expect(response).to have_http_status(:unprocessable_content)
      post update_individual_result_overwrite_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 999, candidate_action: 'keep')
      expect(response).to have_http_status(:unprocessable_content)
      expect(stored_actions).to eq(700 => 'correct', 701 => 'keep', 702 => 'delete')
    end

    it 'is refused (409) while a build holds the lease, writing nothing', :aggregate_failures do
      hold_lease_elsewhere!
      before = File.binread(phase5_path)

      post update_individual_result_overwrite_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 700, candidate_action: 'keep')

      expect(response).to have_http_status(:conflict)
      expect(File.binread(phase5_path)).to eq(before)
    end

    it 'toggles the lap merge of a deletion', :aggregate_failures do
      post update_individual_result_merge_candidate_path(file_path: source_path, kind: 'relay', candidate_id: 702, merge: '0')

      expect(response.parsed_body).to include('success' => true, 'merge' => false)
      expect(stored_block.dig('snapshot', 'candidates').find { |row| row['id'] == 702 }['merge']).to be false
    end

    it 'applies a bulk operation to the relay block', :aggregate_failures do
      post bulk_update_individual_result_overwrite_path(file_path: source_path, kind: 'relay', operation: 'clear_all_deletions')

      expect(response.parsed_body).to include('success' => true)
      expect(response.parsed_body['changes'].keys).to eq(['702'])
      expect(stored_actions[702]).not_to eq('delete')
    end

    it 'leaves the individual endpoints on the individual block without kind', :aggregate_failures do
      post update_individual_result_overwrite_candidate_path(file_path: source_path, candidate_id: 700, candidate_action: 'keep')

      expect(response).to have_http_status(:unprocessable_content)
      expect(stored_actions[700]).to eq('correct')
    end
  end
end
