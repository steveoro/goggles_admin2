# frozen_string_literal: true

require 'rails_helper'

# DataFix::OverwriteMetadata with the relay block (plan phase C3: '_meta.relay_result_overwrite', RELAY_META_KEY,
# DataFix::RelayResultOverwriteReconciler), on the 'relay overwrite fixture'.
RSpec.describe DataFix::OverwriteMetadata do
  include_context 'with a relay overwrite fixture'

  let(:key) { described_class::RELAY_META_KEY }
  let(:phase5_path) { File.join(tmp_dir, 'relay-overwrite-lt4-phase5.json') }
  let!(:stored) { store_relay('120-159', "2'50.00") }
  let!(:staged) { stage_relay('160-199', "2'50.00") }

  def refresh(overwrite = nil) = described_class.refresh_overwrite(overwrite:, meeting_id: meeting.id, import_rows: staged_relay_rows, key:)

  it 'builds the relay block with its own switches and the relay reconciler', :aggregate_failures do
    block = refresh

    expect(block).to include('correction_enabled' => true, 'purge_enabled' => false)
    expect(block['snapshot']).to include('version' => DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION)
    expect(block['snapshot']['candidates'].sole).to include('id' => stored.id, 'action' => 'correct', 'merge_target_import_key' => staged.import_key)
    expect(described_class.current_overwrite?(block, key:)).to be(true)
  end

  it "carries the operator's choice and the switches across a refresh", :aggregate_failures do
    block = refresh.merge('purge_enabled' => true)
    block['snapshot'] = DataFix::RelayResultOverwriteReconciler.update_action(snapshot: block['snapshot'], candidate_id: stored.id, action: 'keep')

    again = refresh(block)

    expect(again['purge_enabled']).to be(true)
    expect(again['snapshot']['candidates'].sole['action']).to eq('keep')
  end

  it 'stores and reads only the relay block of the Phase 5 file', :aggregate_failures do
    File.write(phase5_path, JSON.generate('_meta' => { described_class::META_KEY => { 'keep' => 'me' } }, 'programs' => []))
    described_class.store_overwrite!(phase5_path, refresh, key:)

    payload, block = described_class.read_overwrite_metadata!(phase5_path, key:)
    expect(payload['_meta'][described_class::META_KEY]).to eq('keep' => 'me')
    expect(block['snapshot']['candidates'].sole['id']).to eq(stored.id)
    expect(described_class.stored_overwrite(phase5_path, key:)).to eq(payload['_meta'][key])
  end

  it 'says which block is missing or of an unknown version', :aggregate_failures do
    File.write(phase5_path, JSON.generate('_meta' => {}))
    expect { described_class.read_overwrite_metadata!(phase5_path, key:) }.to raise_error(ArgumentError, 'Relay-result overwrite metadata not found')

    expect(described_class.outdated_snapshot_error({ 'snapshot' => { 'version' => 4, 'candidates' => [] } }, key:))
      .to start_with('Outdated relay-result overwrite snapshot (v4, current v5)')
  end

  it 'counts the move reasons of the relay corrections (a relay category holds a dash)' do
    candidate = { 'action' => 'correct', 'meeting_program_key' => '1-M4X50SL-120-159-X', 'merge_target_program_key' => '1-M4X50SL-160-199-F' }

    expect(described_class.move_reasons_of(candidate, key:)).to eq(%w[category gender])
  end

  it 'finds the candidate a staged relay corrects (merge_target_for)' do
    File.write(phase5_path, JSON.generate('_meta' => { key => refresh }, 'programs' => []))
    allow(described_class).to receive(:overwrite_phase5_path_for).and_return(phase5_path)

    expect(described_class.merge_target_for(staged)).to include('id' => stored.id)
  end
end
