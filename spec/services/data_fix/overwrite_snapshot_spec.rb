# frozen_string_literal: true

require 'rails_helper'

# The generic snapshot layer configured for another reconciler (labels, scope keys, default action, plan target),
# and the reconciler's own configuration (unchanged messages, version and metadata key).
RSpec.describe DataFix::OverwriteSnapshot do
  subject(:layer) do
    described_class.new(
      metadata_key: 'relay_result_overwrite', version: 1, supported_versions: [1], label: 'relay-result', row_label: 'MRR',
      scope_keys: %w[id meeting_program_id team_id], fingerprint_keys: %w[target_state],
      default_action: ->(candidate) { candidate['target_state'] == 'target_unbound' ? 'correct' : 'keep' },
      plan_target: ->(current) { { 'import_key' => current['merge_target_import_key'] } }
    )
  end

  def row(id, target_state:, **extra)
    { 'id' => id, 'meeting_program_id' => 10 + id, 'team_id' => 3, 'target_state' => target_state,
      'merge_target_import_key' => "target-#{id}" }.merge(extra)
  end

  describe '#snapshot' do
    it 'writes its version and gives each row the configured default action', :aggregate_failures do
      snapshot = layer.snapshot([row(1, target_state: 'target_unbound'), row(2, target_state: 'target_bound')])

      expect(snapshot['version']).to eq(1)
      expect(snapshot['candidates'].pluck('action')).to eq(%w[correct keep])
    end
  end

  describe '#update_candidate' do
    it 'yields the row to change and returns the snapshot with its version' do
      snapshot = layer.snapshot([row(1, target_state: 'target_bound')])

      updated = layer.update_candidate(snapshot, 1) { |candidate| candidate['note'] = 'seen' }

      expect(updated).to include('version' => 1, 'candidates' => [include('id' => 1, 'note' => 'seen')])
    end

    it 'names the configured subject for an unknown row' do
      snapshot = layer.snapshot([])

      expect { layer.update_candidate(snapshot, 7) { nil } }
        .to raise_error(ArgumentError, 'Unknown relay-result overwrite candidate 7')
    end
  end

  describe '#commit_plan_for' do
    it 'never runs the discovery when every row is kept' do
      snapshot = layer.snapshot([row(1, target_state: 'target_bound')])

      plan = layer.commit_plan_for(snapshot:, discover: -> { raise 'discovery not expected' })

      expect(plan).to eq('delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {})
    end

    it 'plans a correction with the configured target' do
      snapshot = layer.snapshot([row(1, target_state: 'target_unbound')])

      plan = layer.commit_plan_for(snapshot:, discover: -> { [row(1, target_state: 'target_unbound')] })

      expect(plan['reassign_targets']).to eq(1 => { 'import_key' => 'target-1' })
    end

    it 'fails closed on a drifted scope key, naming the configured row label' do
      snapshot = layer.snapshot([row(1, target_state: 'target_unbound')])

      expect { layer.commit_plan_for(snapshot:, discover: -> { [row(1, target_state: 'target_unbound', 'team_id' => 4)] }) }
        .to raise_error(ArgumentError, 'Stale relay-result overwrite snapshot for MRR 1')
    end
  end

  describe '#metadata_key' do
    let(:dir) { Dir.mktmpdir('overwrite-snapshot-') }
    let(:phase5_path) { File.join(dir, 'phase5.json') }

    before(:each) { File.write(phase5_path, JSON.generate('_meta' => { 'individual_result_overwrite' => { 'snapshot' => 'individual' } })) }
    after(:each) { FileUtils.rm_rf(dir) }

    it 'names a block of its own in DataFix::OverwriteMetadata, beside the default one', :aggregate_failures do
      DataFix::OverwriteMetadata.store_overwrite!(phase5_path, { 'snapshot' => 'relay' }, key: layer.metadata_key)

      expect(DataFix::OverwriteMetadata.stored_overwrite(phase5_path, key: layer.metadata_key)).to eq('snapshot' => 'relay')
      expect(DataFix::OverwriteMetadata.stored_overwrite(phase5_path)).to eq('snapshot' => 'individual')
    end
  end

  describe 'the configuration of DataFix::IndividualResultOverwriteReconciler' do
    let(:reconciler_layer) { DataFix::IndividualResultOverwriteReconciler.overwrite_snapshot }

    it 'keeps the metadata key, the snapshot versions and the message labels', :aggregate_failures do
      expect(reconciler_layer.metadata_key).to eq(DataFix::OverwriteMetadata::META_KEY)
      expect(reconciler_layer.version).to eq(DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION)
      expect(reconciler_layer.supported_versions).to eq([2, 3, 4, 5])
      expect { DataFix::IndividualResultOverwriteReconciler.update_action(snapshot: { 'version' => 4, 'candidates' => [] }, candidate_id: 5, action: 'keep') }
        .to raise_error(ArgumentError, 'Unknown individual-result overwrite candidate 5')
    end
  end
end
