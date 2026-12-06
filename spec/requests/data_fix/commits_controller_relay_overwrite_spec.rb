# frozen_string_literal: true

require 'rails_helper'

# The relay block of a re-import (_meta.relay_result_overwrite) on the commit summary and at the Commit click: the
# counts and move reasons next to the individual ones, and the purge acknowledgement covering the stored relays to delete.
RSpec.describe DataFix::CommitsController, :data_fix_commit do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:temp_dir) { Dir.mktmpdir }
  let(:new_dir) { File.join(temp_dir, 'results.new', '262').tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:source_file) { File.join(new_dir, 'relay_summary-lt4.json') }
  let(:phase1_file) { source_file.sub('.json', '-phase1.json') }
  let(:phase5_file) { source_file.sub('.json', '-phase5.json') }
  let(:season) { FactoryBot.create(:season) }
  let(:swimming_pool) { FactoryBot.create(:swimming_pool) }
  let(:relay_key) { DataFix::OverwriteMetadata::RELAY_META_KEY }
  let(:candidates) do
    base = { 'meeting_program_id' => 200, 'team_id' => 2, 'minutes' => 2, 'seconds' => 53, 'hundredths' => 55, 'review_required' => false,
             'review_reasons' => [], 'merge' => false, 'meeting_program_key' => '1-S4X50SL-160-199-F' }
    [base.merge('id' => 700, 'target_state' => 'target_unbound', 'action' => 'correct', 'merge_target_program_key' => '1-S4X50SL-120-159-F'),
     base.merge('id' => 701, 'target_state' => 'target_bound', 'action' => 'delete', 'merge' => true),
     base.merge('id' => 702, 'target_state' => 'target_bound', 'action' => 'delete'),
     base.merge('id' => 703, 'target_state' => 'target_conflict', 'action' => 'keep', 'review_required' => true)]
  end
  let(:relay_block) do
    { 'correction_enabled' => true, 'purge_enabled' => true,
      'snapshot' => { 'version' => DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION, 'candidates' => candidates } }
  end
  let(:phase1_data) do
    {
      'season_id' => season.id, 'name' => 'Relay Summary Meeting', 'code' => "relaysummary#{rand(100_000)}", 'header_year' => '2026/2027',
      'header_date' => '2026-10-24', 'edition' => 1, 'edition_type_id' => GogglesDb::EditionType::ORDINAL_ID,
      'timing_type_id' => GogglesDb::TimingType::AUTOMATIC_ID, 'dateYear1' => 2026, 'dateMonth1' => 10, 'dateDay1' => 24,
      'meeting_session' => [
        { 'id' => nil, 'description' => 'Session 1', 'session_order' => 1, 'scheduled_date' => '2026-10-24',
          'day_part_type_id' => GogglesDb::DayPartType::MORNING_ID,
          'swimming_pool' => { 'id' => swimming_pool.id, 'name' => swimming_pool.name, 'nick_name' => swimming_pool.nick_name,
                               'address' => swimming_pool.address, 'pool_type_id' => swimming_pool.pool_type_id,
                               'lanes_number' => swimming_pool.lanes_number, 'city_id' => swimming_pool.city_id } }
      ]
    }
  end

  before(:each) do
    File.write(source_file, JSON.pretty_generate('_meta' => { 'meeting_only' => true }, 'layoutType' => 4,
                                                 'meetingName' => 'Relay Summary Meeting', 'events' => []))
    PhaseFileManager.new(phase1_file).write!(data: phase1_data, meta: { 'generator' => 'spec' })
    PhaseFileManager.new(phase5_file).write!(data: { 'programs' => [] }, meta: { relay_key => relay_block })
    sign_in_admin(admin_user)
    allow_commit_guards
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  describe 'GET /data_fix/commit_summary' do
    it 'lists the stored relays moved, deleted (merged), kept and to review, with the move reasons', :aggregate_failures do
      get data_fix_commit_summary_path(file_path: source_file)

      expect(response).to be_successful
      rows = response.parsed_body.css('#commit-summary-counts tr[data-relay-overwrite-row]').to_h do |row|
        [row['data-relay-overwrite-row'], row.css('td')[1].text.strip]
      end
      expect(rows).to eq('moves' => '1', 'move_category' => '1', 'deleted' => '2', 'kept' => '1', 'review' => '1')
      expect(response.parsed_body.at_css('tr[data-relay-overwrite-row="deleted"]').text).to include(I18n.t('data_import.data_fix.relay_summary_merged', count: 1))
    end

    it 'asks for the purge acknowledgement of the stored relays to delete', :aggregate_failures do
      get data_fix_commit_summary_path(file_path: source_file)

      page = response.parsed_body
      expect(page.at_css('#commit-purge-ack')).to be_present
      expect(page.at_css('#commit-purge-warning').text).to include(I18n.t('data_import.data_fix.relay_result_purge_required_help', count: 2))
      expect(page.at_css('label[for="commit-purge-ack"]').text).to eq(I18n.t('data_import.data_fix.purge_ack_total', count: 2))
    end

    it 'shows deletions marked while Purge is off as inactive, without the acknowledgement', :aggregate_failures do
      PhaseFileManager.new(phase5_file).write!(data: { 'programs' => [] }, meta: { relay_key => relay_block.merge('purge_enabled' => false) })
      get data_fix_commit_summary_path(file_path: source_file)

      page = response.parsed_body
      expect(page.at_css('#commit-purge-ack')).to be_nil
      expect(page.at_css('tr[data-relay-overwrite-row="delete_inactive"] td').next_element.text.strip).to eq('2')
      expect(page.at_css('tr[data-relay-overwrite-row="deleted"]')).to be_nil
    end
  end

  describe 'POST /data_fix/commit_phase6' do
    it 'needs the purge acknowledgement for relay deletions alone', :aggregate_failures do
      expect { post commit_phase6_path(file_path: source_file) }.not_to change(Ops::CommitReport, :count)

      expect(response).to redirect_to(data_fix_commit_summary_path(file_path: source_file))
      expect(flash[:alert]).to eq(I18n.t('data_import.data_fix.individual_result_purge_confirmation_required', count: 2))
    end

    it 'does not ask for it when Purge is off for the relays' do
      PhaseFileManager.new(phase5_file).write!(data: { 'programs' => [] }, meta: { relay_key => relay_block.merge('purge_enabled' => false) })
      post commit_phase6_path(file_path: source_file)

      expect(flash[:alert]).to be_blank
    end
  end
end
