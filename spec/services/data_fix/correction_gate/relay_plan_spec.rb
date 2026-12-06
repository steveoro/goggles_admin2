# frozen_string_literal: true

require 'rails_helper'

# DataFix::CorrectionGate::RelayPlan (plan phase C3): the relay overwrite block read as the commit reads it.
RSpec.describe DataFix::CorrectionGate::RelayPlan do
  let(:rows) do
    [{ import_key: 'k-bound', team_id: 7, bound_id: 10 }, { import_key: 'k-moved', team_id: 7 }, { import_key: 'k-new', team_id: 7 }]
  end
  let(:version) { DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION }
  let(:plan) do
    { 'delete_ids' => [30], 'merge_targets' => { 31 => { 'import_key' => 'k-bound' } }, 'reassign_targets' => { 20 => { 'import_key' => 'k-moved' } } }
  end

  def relay_plan(block) = described_class.new(rows, overwrite: block, meeting_id: 5, import_rows: [])

  def block(correction: true, purge: true, version: self.version)
    { 'correction_enabled' => correction, 'purge_enabled' => purge, 'snapshot' => { 'version' => version, 'candidates' => [] } }
  end

  it 'targets the stored relay a correction moves (via reassign, never a team change) and creates only the rest', :aggregate_failures do
    allow(DataFix::RelayResultOverwriteReconciler).to receive(:commit_plan_for).and_return(plan)
    read = relay_plan(block)

    expect(read.targets.keys).to contain_exactly(10, 20)
    expect(read.targets[20].sole).to include(import_key: 'k-moved', via: 'reassign', team_change: false)
    expect(read.team_change?(read.targets[20].sole, { team_id: 8 })).to be(false)
    expect(read.created.pluck(:import_key)).to eq(['k-new'])
    expect(read.deleted_ids).to contain_exactly(30, 31)
    expect([read.purge_enabled?, read.error]).to eq([true, nil])
    expect(DataFix::RelayResultOverwriteReconciler).to have_received(:commit_plan_for)
      .with(meeting_id: 5, import_rows: [], snapshot: block['snapshot'], correction_enabled: true, purge_enabled: true)
  end

  it 'is the plain binding without a block, or with both modes off' do
    [nil, block(correction: false, purge: false)].each do |overwrite|
      read = relay_plan(overwrite)
      expect([read.targets.keys, read.created.pluck(:import_key), read.deleted_ids]).to eq([[10], %w[k-moved k-new], []])
    end
  end

  it 'gives the error the commit would raise for a snapshot it refuses', :aggregate_failures do
    expect(relay_plan(block(version: 2)).error).to eq('Invalid relay-result overwrite snapshot')
    allow(DataFix::RelayResultOverwriteReconciler).to receive(:commit_plan_for).and_raise(ArgumentError, 'Stale relay-result overwrite snapshot for MRR 20')
    expect(relay_plan(block).error).to eq('Stale relay-result overwrite snapshot for MRR 20')
  end
end
