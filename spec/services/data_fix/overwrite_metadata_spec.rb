# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::OverwriteMetadata do
  let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }

  # A discovered candidate (as IndividualResultOverwriteReconciler#discover returns it: default action, merge off).
  def candidate(id, target_state:, **extra)
    row = { 'id' => id, 'meeting_program_id' => 200 + id, 'swimmer_id' => 1, 'team_id' => 2, 'minutes' => 0, 'seconds' => 36,
            'hundredths' => 5, 'target_state' => target_state, 'merge_target_state' => target_state,
            'merge_target_import_key' => target_state == 'target_missing' ? nil : "import-#{id}",
            'review_required' => false, 'review_reasons' => [], 'merge' => false }.merge(extra)
    row['action'] = reconciler.default_action_for(row) unless extra.key?('action')
    row
  end

  def stub_discovery(candidates)
    allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: candidates))
  end

  def stored_block(candidates, correction: true, purge: false, version: reconciler::SNAPSHOT_VERSION)
    { 'correction_enabled' => correction, 'purge_enabled' => purge, 'snapshot' => { 'version' => version, 'candidates' => candidates } }
  end

  def actions_of(overwrite)
    overwrite.dig('snapshot', 'candidates').to_h { |row| [row['id'], row['action']] }
  end

  describe '.refresh_overwrite' do
    it 'starts from the defaults without a stored block: correction on, purge off, the discovered candidates' do
      stub_discovery([candidate(1, target_state: 'target_unbound'), candidate(2, target_state: 'target_missing')])

      overwrite = described_class.refresh_overwrite(overwrite: nil, meeting_id: 9, import_rows: [])

      expect(overwrite).to include('correction_enabled' => true, 'purge_enabled' => false)
      expect(overwrite['snapshot']['version']).to eq(reconciler::SNAPSHOT_VERSION)
      expect(actions_of(overwrite)).to eq(1 => 'correct', 2 => 'keep')
    end

    it 'keeps the stored switches and the operator choices by id, drops the rows gone and adds the new ones' do
      stored = stored_block([candidate(1, target_state: 'target_unbound', 'action' => 'keep'),
                             candidate(2, target_state: 'target_missing', 'action' => 'delete'),
                             candidate(3, target_state: 'target_missing', 'action' => 'delete')],
                            correction: false, purge: true)
      stub_discovery([candidate(1, target_state: 'target_unbound'), candidate(2, target_state: 'target_missing'),
                      candidate(4, target_state: 'target_unbound')])

      overwrite = described_class.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: [])

      expect(overwrite).to include('correction_enabled' => false, 'purge_enabled' => true)
      expect(actions_of(overwrite)).to eq(1 => 'keep', 2 => 'delete', 4 => 'correct')
    end

    it 'takes the default action when the stored one is not valid for the current candidate any more' do
      stored = stored_block([candidate(1, target_state: 'target_unbound', 'action' => 'correct', 'disqualified' => true),
                             candidate(2, target_state: 'target_missing', 'action' => 'delete')])
      stub_discovery([candidate(1, target_state: 'target_bound', 'disqualified' => true),
                      candidate(2, target_state: 'target_conflict')])

      overwrite = described_class.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: [])

      expect(actions_of(overwrite)).to eq(1 => 'keep', 2 => 'keep')
    end

    it 'recomputes an action that was only the default of the stored row (no operator choice)' do
      stored = stored_block([candidate(1, target_state: 'target_missing')]) # (kept by default)
      stub_discovery([candidate(1, target_state: 'target_unbound')])

      overwrite = described_class.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: [])

      expect(actions_of(overwrite)).to eq(1 => 'correct')
    end

    it 'carries the merge flag of a deletion only while its merge target is unchanged' do
      stored = stored_block([candidate(1, target_state: 'target_bound', 'action' => 'delete', 'merge' => false),
                             candidate(2, target_state: 'target_bound', 'action' => 'delete', 'merge' => false)], purge: true)
      stub_discovery([candidate(1, target_state: 'target_bound'),
                      candidate(2, target_state: 'target_bound', 'merge_target_import_key' => 'import-moved')])

      rows = described_class.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: [])['snapshot']['candidates']

      expect(rows.to_h { |row| [row['id'], [row['action'], row['merge']]] }).to eq(1 => ['delete', false], 2 => ['delete', true])
    end

    it 'carries the choices of a pre-v4 snapshot (normalized first) and reads the legacy switch' do
      legacy = { 'enabled' => true, 'snapshot' => { 'version' => 3, 'candidates' => [
        { 'id' => 1, 'meeting_program_id' => 201, 'swimmer_id' => 1, 'team_id' => 2, 'minutes' => 0, 'seconds' => 36,
          'hundredths' => 5, 'target_state' => 'target_missing', 'selected' => true }
      ] } }
      stub_discovery([candidate(1, target_state: 'target_missing')])

      overwrite = described_class.refresh_overwrite(overwrite: legacy, meeting_id: 9, import_rows: [])

      expect(overwrite).to include('correction_enabled' => true, 'purge_enabled' => false)
      expect(overwrite).not_to have_key('enabled')
      expect(actions_of(overwrite)).to eq(1 => 'delete')
      expect(overwrite['snapshot']['candidates'].first).not_to have_key('selected')
    end

    it 'rebuilds a corrupt snapshot from the discovery, keeping the switches' do
      corrupt = { 'correction_enabled' => false, 'purge_enabled' => true, 'snapshot' => { 'version' => 4 } }
      stub_discovery([candidate(1, target_state: 'target_unbound')])

      overwrite = described_class.refresh_overwrite(overwrite: corrupt, meeting_id: 9, import_rows: [])

      expect(overwrite).to include('correction_enabled' => false, 'purge_enabled' => true)
      expect(actions_of(overwrite)).to eq(1 => 'correct')
    end
  end

  describe '.readable_overwrite and .current_overwrite?' do
    it 'reads a valid block (normalized) and answers nil for a missing or malformed one, without raising' do
      expect(described_class.readable_overwrite(stored_block([]))).to include('correction_enabled' => true)
      expect(described_class.readable_overwrite(nil)).to be_nil
      expect(described_class.readable_overwrite('x')).to be_nil
      expect(described_class.readable_overwrite({ 'enabled' => true, 'snapshot' => { 'version' => 4 } })).to be_nil
      expect(described_class.readable_overwrite({ 'enabled' => true, 'snapshot' => { 'version' => 9, 'candidates' => [] } })).to be_nil
    end

    it 'is current only for a valid v4 block with a snapshot' do
      expect(described_class.current_overwrite?(stored_block([candidate(1, target_state: 'target_missing')]))).to be true
      expect(described_class.current_overwrite?(stored_block([], version: 3))).to be false
      expect(described_class.current_overwrite?({ 'correction_enabled' => true, 'purge_enabled' => false })).to be false
      expect(described_class.current_overwrite?({ 'correction_enabled' => true, 'snapshot' => { 'version' => 4 } })).to be false
      expect(described_class.current_overwrite?(nil)).to be false
    end
  end

  describe '.store_overwrite!' do
    let(:dir) { Dir.mktmpdir('overwrite-metadata-') }
    let(:path) { File.join(dir, 'source-phase5.json') }

    after(:each) { FileUtils.rm_rf(dir) }

    it 're-reads the file and replaces only the overwrite block (programs and other metadata written meanwhile survive)' do
      File.write(path, JSON.generate('_meta' => { 'built' => { 'by' => 'auto' }, 'individual_result_overwrite' => { 'old' => true } },
                                     'name' => 'phase5', 'programs' => [{ 'event_code' => '50SL' }]))

      described_class.store_overwrite!(path, stored_block([]))

      payload = JSON.parse(File.read(path))
      expect(payload['programs']).to eq([{ 'event_code' => '50SL' }])
      expect(payload['_meta']['built']).to eq('by' => 'auto')
      expect(payload['_meta']['individual_result_overwrite']).to eq(stored_block([]))
      expect(Dir.children(dir)).to eq(['source-phase5.json'])
    end
  end

  describe '.refresh_phase5!' do
    let(:tmp_dir) { Dir.mktmpdir('overwrite-refresh-') }
    let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }

    after(:each) { FileUtils.rm_rf(tmp_dir) }

    def write_phase5(meta: {})
      PhaseFileManager.new(pipeline.phase_path(5)).write_payload!('_meta' => meta, 'name' => 'phase5', 'programs' => [])
    end

    def stage_row!
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'overwrite-refresh-mir', phase_file_path: pipeline.source_path,
                                                           swimmer_key: 'X|Y|1980')
    end

    it 'discovers with the Phase 1 meeting and the staged rows of the source, and stores the block' do
      write_phase5(meta: { 'built' => { 'by' => 'auto' } })
      row = stage_row!
      stub_discovery([candidate(1, target_state: 'target_unbound')])

      overwrite = described_class.refresh_phase5!(pipeline)

      expect(reconciler).to have_received(:new).with(meeting_id: 19_001, import_rows: [row])
      stored = JSON.parse(File.read(pipeline.phase_path(5)))['_meta']
      expect(stored['individual_result_overwrite']).to eq(overwrite)
      expect(stored['built']).to eq('by' => 'auto')
      expect(actions_of(overwrite)).to eq(1 => 'correct')
    end

    it 'leaves a current block alone when asked to (a review GET) and refreshes it otherwise' do
      current = stored_block([candidate(1, target_state: 'target_missing')])
      write_phase5(meta: { 'individual_result_overwrite' => current })
      stage_row!
      stub_discovery([candidate(1, target_state: 'target_missing'), candidate(2, target_state: 'target_unbound')])

      expect(described_class.refresh_phase5!(pipeline, keep_current: true)['snapshot']['candidates'].size).to eq(1)
      expect(reconciler).not_to have_received(:new)
      expect(actions_of(described_class.refresh_phase5!(pipeline))).to eq(1 => 'keep', 2 => 'correct')
    end

    it 'leaves a result-free source alone (nothing staged), unless asked to build the block anyway' do
      File.write(pipeline.source_path, JSON.generate('layoutType' => 4, 'events' => []))
      write_phase5
      stub_discovery([])
      before = File.read(pipeline.phase_path(5))

      expect(described_class.refresh_phase5!(pipeline)).to be_nil
      expect(File.read(pipeline.phase_path(5))).to eq(before)

      overwrite = described_class.refresh_phase5!(pipeline, skip_result_free: false)
      expect(overwrite['snapshot']).to eq('version' => reconciler::SNAPSHOT_VERSION, 'candidates' => [])
    end

    it 'yields the refreshed block before storing it (the toggle sets its switch)' do
      write_phase5
      stage_row!
      stub_discovery([])

      described_class.refresh_phase5!(pipeline) { |overwrite| overwrite.merge('purge_enabled' => true) }

      expect(JSON.parse(File.read(pipeline.phase_path(5))).dig('_meta', 'individual_result_overwrite', 'purge_enabled')).to be true
    end
  end
end
