# frozen_string_literal: true

require 'rails_helper'

# The relay overwrite block in the commit preflight (plan phase C3: '_meta.relay_result_overwrite'), checked as
# Import::Committers::RelayOverwrite#prepare! checks it before writing.
RSpec.describe Import::CommitPreflight do
  let(:tmp_dir) { Dir.mktmpdir('preflight-relay-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }
  let(:category_code) { GogglesDb::CategoryType.where(season_id: 242, relay: false).pick(:code) }
  let(:version) { DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  before(:each) do
    PhaseFileManager.new(pipeline.phase_path(4)).write!(data: { 'sessions' => [{ 'session_order' => 1, 'events' => [{ 'key' => '50SL', 'session_order' => 1 }] }] },
                                                        meta: {})
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!(
      'name' => 'phase5', 'programs' => [{ 'session_order' => 1, 'event_key' => '50SL', 'event_code' => '50SL', 'category_code' => category_code,
                                           'gender_code' => 'M', 'relay' => false }]
    )
    pipeline.reload!
  end

  def store_relay_block!(block)
    payload = JSON.parse(File.read(pipeline.phase_path(5)))
    payload['_meta'] = { DataFix::OverwriteMetadata::RELAY_META_KEY => block }
    File.write(pipeline.phase_path(5), JSON.generate(payload))
    pipeline.reload!
  end

  def result = described_class.new(pipeline:).call
  def codes(rows) = rows.pluck(:code)

  it 'says nothing with both modes off' do
    store_relay_block!('correction_enabled' => false, 'purge_enabled' => false, 'snapshot' => { 'version' => version, 'candidates' => [] })

    expect(codes(result.errors)).to be_empty
  end

  it 'reports a malformed or unknown-version snapshot as invalid' do
    store_relay_block!('correction_enabled' => true, 'purge_enabled' => false, 'snapshot' => { 'version' => 2, 'candidates' => [] })

    expect(codes(result.errors)).to eq(['relay_overwrite_snapshot_invalid'])
  end

  it 'reports a stale selection of the current version (a stored relay that changed)' do
    store_relay_block!('correction_enabled' => true, 'purge_enabled' => false,
                       'snapshot' => { 'version' => version, 'candidates' => [{ 'id' => 1, 'action' => 'correct', 'target_state' => 'target_unbound',
                                                                                'meeting_program_id' => 1, 'team_id' => 1, 'minutes' => 2,
                                                                                'seconds' => 50, 'hundredths' => 0 }] })

    error = result.errors.sole
    expect(error).to include(code: 'relay_overwrite_snapshot_invalid', phase: 5)
    expect(error[:message]).to include('Stale relay-result overwrite snapshot for MRR 1')
  end

  it 'reports the deletions still referenced by another table (RelayResultReferences, Main would refuse them)', :aggregate_failures do
    stub_const('Import::Committers::RelayResultReferences::TABLES', %w[meeting_relay_swimmers])
    deleted, free = FactoryBot.create_list(:meeting_relay_result, 2)
    FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: deleted)
    store_relay_block!('correction_enabled' => true, 'purge_enabled' => true, 'snapshot' => { 'version' => version, 'candidates' => [] })
    allow(DataFix::RelayResultOverwriteReconciler).to receive(:commit_plan_for)
      .and_return('delete_ids' => [free.id], 'merge_targets' => { deleted.id => { 'import_key' => 'k' } }, 'reassign_targets' => {})

    error = result.errors.find { |row| row[:code] == 'relay_overwrite_deletions_referenced' }
    expect(error).to include(count: 1, details: [deleted.id])
    expect(error[:message]).to include("relay result #{deleted.id}: meeting_relay_swimmers 1")
  end

  it 'warns about the rows to review and the deletions inert while Purge is off' do
    candidates = [{ 'id' => 5, 'action' => 'delete', 'target_state' => 'target_bound' }, { 'id' => 6, 'action' => 'keep', 'target_state' => 'target_conflict' }]
    store_relay_block!('correction_enabled' => true, 'purge_enabled' => false, 'snapshot' => { 'version' => version, 'candidates' => candidates })
    allow(DataFix::RelayResultOverwriteReconciler).to receive(:commit_plan_for).and_return('delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {})

    expect(result.warnings).to include(include(code: 'relay_overwrite_purge_inactive', count: 1), include(code: 'relay_overwrite_review_required', count: 1))
  end
end
