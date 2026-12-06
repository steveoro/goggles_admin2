# frozen_string_literal: true

require 'rails_helper'

# Snapshot v5 of the individual-result overwrite (0.10.121): the pairing identity, the default actions, the
# rebuild of an older snapshot and the refusals on it.
RSpec.describe DataFix::IndividualResultOverwriteReconciler do
  let(:metadata) { DataFix::OverwriteMetadata }

  def candidate(id, target_state:, **extra)
    { 'id' => id, 'meeting_program_id' => 200 + id, 'swimmer_id' => 1, 'team_id' => 2, 'minutes' => 0, 'seconds' => 36,
      'hundredths' => 5, 'target_state' => target_state, 'merge_target_state' => target_state,
      'merge_target_import_key' => target_state == 'target_missing' ? nil : "import-#{id}",
      'review_required' => false, 'review_reasons' => [], 'merge' => false }.merge(extra)
  end

  def block(candidates, version: described_class::SNAPSHOT_VERSION, purge: false)
    { 'correction_enabled' => true, 'purge_enabled' => purge, 'snapshot' => { 'version' => version, 'candidates' => candidates } }
  end

  def stub_discovery(candidates)
    allow(described_class).to receive(:new).and_return(instance_double(described_class, discover: candidates))
  end

  def actions_of(overwrite) = overwrite.dig('snapshot', 'candidates').to_h { |row| [row['id'], row['action']] }

  describe '.default_action_for (v5)' do
    it 'corrects every candidate with an unbound target, disqualified and zero-time ones included', :aggregate_failures do
      expect(described_class.default_action_for(candidate(1, target_state: 'target_unbound'))).to eq('correct')
      expect(described_class.default_action_for(candidate(1, target_state: 'target_unbound', 'disqualified' => true,
                                                             'disqualification_notes' => 'x'))).to eq('correct')
      expect(described_class.default_action_for(candidate(1, target_state: 'target_unbound', 'seconds' => 0, 'hundredths' => 0)))
        .to eq('correct')
    end

    it 'deletes a provable duplicate (with merge) and keeps anything else', :aggregate_failures do
      duplicate = candidate(1, target_state: 'target_bound', 'provable_duplicate' => true)
      expect(described_class.default_action_for(duplicate)).to eq('delete')
      expect(described_class.default_merge?(duplicate.merge('action' => 'delete'))).to be(true)
      expect(described_class.default_action_for(candidate(1, target_state: 'target_bound'))).to eq('keep')
      expect(described_class.default_action_for(candidate(1, target_state: 'target_missing'))).to eq('keep')
      expect(described_class.default_action_for(candidate(1, target_state: 'target_conflict'))).to eq('keep')
    end

    it 'tells the v4 default of a stored row apart (a disqualified row was kept)', :aggregate_failures do
      dsq = candidate(1, target_state: 'target_unbound', 'disqualified' => true)
      expect(described_class.default_action_for_version(dsq, 4)).to eq('keep')
      expect(described_class.default_action_for_version(dsq, 5)).to eq('correct')
    end

    it 'never resets a row to a deletion in the bulk operations' do
      snapshot = described_class.snapshot([candidate(1, target_state: 'target_bound', 'provable_duplicate' => true, 'action' => 'delete',
                                                        'merge' => true)])

      updated, _changes = described_class.apply_bulk_operation(snapshot:, operation: 'clear_all_deletions')

      expect(updated['candidates'].sole).to include('action' => 'keep', 'merge' => false)
    end
  end

  describe 'the rebuild of an older snapshot (DataFix::OverwriteMetadata.refresh_overwrite)' do
    it 'reads a stored v4 default as a default, not as an operator choice' do
      stub_discovery([candidate(1, target_state: 'target_unbound', 'disqualified' => true, 'action' => 'correct')])
      stored = block([candidate(1, target_state: 'target_unbound', 'disqualified' => true, 'action' => 'keep')], version: 4)

      expect(actions_of(metadata.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: []))).to eq(1 => 'correct')
    end

    it 'carries a v4 operator choice (an action differing from the v4 default)' do
      stub_discovery([candidate(1, target_state: 'target_unbound', 'action' => 'correct')])
      stored = block([candidate(1, target_state: 'target_unbound', 'action' => 'keep')], version: 4)

      expect(actions_of(metadata.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: []))).to eq(1 => 'keep')
    end

    it 'carries a v5 choice to keep a provable duplicate, and the merge flag of a kept default deletion', :aggregate_failures do
      duplicate = candidate(1, target_state: 'target_bound', 'provable_duplicate' => true, 'action' => 'delete', 'merge' => true)
      other = candidate(2, target_state: 'target_bound', 'provable_duplicate' => true, 'action' => 'delete', 'merge' => true)
      stub_discovery([duplicate, other])
      stored = block([duplicate.merge('action' => 'keep', 'merge' => false), other.merge('merge' => false)], purge: true)

      rows = metadata.refresh_overwrite(overwrite: stored, meeting_id: 9, import_rows: [])['snapshot']['candidates']

      expect(rows.to_h { |row| [row['id'], [row['action'], row['merge']]] }).to eq(1 => ['keep', false], 2 => ['delete', false])
    end
  end

  describe 'an outdated stored snapshot' do
    it 'is not current and is named by .outdated_snapshot_error', :aggregate_failures do
      expect(metadata.current_overwrite?(block([], version: 4))).to be(false)
      expect(metadata.outdated_snapshot_error(block([], version: 4)))
        .to eq("Outdated individual-result overwrite snapshot (v4, current v#{described_class::SNAPSHOT_VERSION}): " \
               'open Step 5 or the commit summary to rebuild it')
      expect(metadata.outdated_snapshot_error(block([], version: 2).merge('snapshot' => { 'candidates' => [] }))).to include('(v2,')
      expect(metadata.outdated_snapshot_error(block([]))).to be_nil
      expect(metadata.outdated_snapshot_error(nil)).to be_nil
      expect(metadata.outdated_snapshot_error({ 'correction_enabled' => true })).to be_nil
    end

    it 'is refused by .read_overwrite_metadata! (an action change would store its old defaults as current ones)' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'source-phase5.json')
        File.write(path, JSON.generate('_meta' => { metadata::META_KEY => block([], version: 4) }))

        expect { metadata.read_overwrite_metadata!(path) }.to raise_error(ArgumentError, /Outdated individual-result overwrite snapshot/)
      end
    end
  end

  describe '#discover: the pairing identity (real rows)' do
    let(:season) { FactoryBot.create(:season) }
    let(:meeting) { FactoryBot.create(:meeting, season:) }
    let(:swimmer) { FactoryBot.create(:swimmer) }
    let(:team) { FactoryBot.create(:team) }
    let(:category) { FactoryBot.create(:category_type, season:, code: 'M25') }
    let(:event_type) { GogglesDb::EventType.find_by(code: '100SL') }

    def session(order)
      GogglesDb::MeetingSession.find_by(meeting_id: meeting.id, session_order: order) ||
        FactoryBot.create(:meeting_session, meeting:, session_order: order)
    end

    def program_in(session_order)
      event = FactoryBot.create(:meeting_event, meeting_session: session(session_order), event_type:)
      FactoryBot.create(:meeting_program, meeting_event: event, category_type: category, gender_type: GogglesDb::GenderType.male)
    end

    def existing_in(program)
      FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer:, team:, minutes: 0, seconds: 40, hundredths: 0,
                                                    disqualification_code_type: nil)
    end

    def staged(program_key)
      FactoryBot.create(:data_import_meeting_individual_result, import_key: "#{program_key}/#{swimmer.id}", meeting_program_key: program_key,
                                                                phase_file_path: '/tmp/identity-spec.json', meeting_program_id: nil,
                                                                swimmer_id: swimmer.id, team_id: team.id, minutes: 0, seconds: 40,
                                                                hundredths: 0, meeting_individual_result_id: nil)
    end

    it 'pairs across sessions an event held once, listed as a session change', :aggregate_failures do
      old_mir = existing_in(program_in(1))
      row = staged('2-100SL-M25-M')

      result = described_class.new(meeting_id: meeting.id, import_rows: [row]).discover.sole

      expect(result).to include('id' => old_mir.id, 'merge_target_import_key' => row.import_key, 'action' => 'correct')
      expect(result['review_reasons']).to include('session_change')
    end

    it 'never pairs across sessions an event held in two sessions (heats and final)' do
      program_in(2)
      existing_in(program_in(1))
      row = staged('2-100SL-M30-M')

      result = described_class.new(meeting_id: meeting.id, import_rows: [row]).discover.sole

      expect(result['merge_target_import_key']).to be_nil
    end
  end
end
