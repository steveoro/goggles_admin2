# frozen_string_literal: true

require 'rails_helper'

# The pairing rules and default actions of the relay reconciler (plan phase C3), on staged rows and stored relays of
# one 4x50 SL women event of season 242 (see the 'relay overwrite fixture').
RSpec.describe DataFix::RelayResultOverwriteReconciler do
  include_context 'with a relay overwrite fixture'

  def candidate_of(mrr, candidates = relay_candidates) = candidates.find { |candidate| candidate['id'] == mrr.id }

  describe '#discover, pairing per team across the programs of the event' do
    it "pairs by the unique exact time: 'correct' moves the stored relay to the program of the staged one", :aggregate_failures do
      stored = store_relay('120-159', "2'50.00", members: [0, 1, 2, 3])
      staged = stage_relay('160-199', "2'50.00", members: [0, 1, 2, 3])

      candidate = candidate_of(stored)
      expect(candidate).to include('target_state' => 'target_unbound', 'pairing_step' => 'time', 'action' => 'correct', 'merge' => false,
                                   'merge_target_import_key' => staged.import_key, 'merge_target_program_key' => '1-S4X50SL-160-199-F',
                                   'merge_target_meeting_program_id' => relay_overwrite_program('160-199').id,
                                   'meeting_program_key' => '1-S4X50SL-120-159-F', 'reconciliation_kind' => 'category_correction_exact',
                                   'review_required' => false, 'review_reasons' => [], 'swimmer_count' => 4, 'merge_target_swimmer_count' => 4)
    end

    it 'pairs with a new program of the event (no program id yet: the event comes from the session order and the code)' do
      stored = store_relay('120-159', "2'50.00")
      stage_relay('200-239', "2'50.00", program: nil)

      expect(candidate_of(stored)).to include('target_state' => 'target_unbound', 'action' => 'correct', 'merge_target_meeting_program_id' => nil,
                                              'merge_target_program_key' => '1-S4X50SL-200-239-F')
    end

    it "pairs a tie in order ('tied_time': staged in source order, stored by id) when the stored relays have no swimmers", :aggregate_failures do
      stored = store_relay('120-159', "2'53.55")
      first = stage_relay('160-199', "2'53.55")
      second = stage_relay('200-239', "2'53.55", program: nil)

      candidates = relay_candidates
      expect(candidates.size).to eq(1)
      expect(candidate_of(stored, candidates)).to include('pairing_step' => 'tied_time', 'merge_target_import_key' => first.import_key, 'action' => 'correct',
                                                          'same_time_import_keys' => [first.import_key, second.import_key])
    end

    it 'pairs by the swimmer set when the times differ, one candidate each way' do
      stored = store_relay('120-159', "2'58.00", members: [4, 5, 6, 7])
      store_relay('120-159', "2'40.00", members: [0, 1, 2, 3])
      stage_relay('160-199', "2'55.00", members: [0, 1, 2, 8])
      staged = stage_relay('200-239', "2'57.00", members: [4, 5, 6, 7], program: nil)

      expect(candidate_of(stored)).to include('pairing_step' => 'swimmers', 'merge_target_import_key' => staged.import_key,
                                              'reconciliation_kind' => 'category_correction_timing_change', 'timing_delta_hundredths' => 100)
    end

    it "pairs the unique leftover and lists a time more than two seconds away for review ('timing_delta')" do
      stored = store_relay('120-159', "3'05.00")
      staged = stage_relay('160-199', "3'01.00")

      expect(candidate_of(stored)).to include('pairing_step' => 'leftover', 'merge_target_import_key' => staged.import_key, 'action' => 'correct',
                                              'review_required' => true, 'review_reasons' => ['timing_delta'])
    end

    it "flags a stored relay whose swimmers are not the staged ones ('swimmers_differ'), still a correction by default" do
      stored = store_relay('120-159', "2'50.00", members: [0, 1, 2, 3])
      stage_relay('160-199', "2'50.00", members: [0, 1, 2, 8])

      expect(candidate_of(stored)).to include('action' => 'correct', 'review_reasons' => ['swimmers_differ'])
    end

    it 'never pairs across teams, across events or by a zero time', :aggregate_failures do
      other_team = FactoryBot.create(:team)
      other_session = FactoryBot.create(:meeting_session, meeting:, session_order: 2)
      other_event = FactoryBot.create(:meeting_event, meeting_session: other_session, event_type: relay_event_type)
      store_relay('120-159', "2'50.00", team_record: other_team)
      in_other_event = store_relay('120-159', "2'45.00", program: relay_overwrite_program('120-159', event_record: other_event))
      zero_a = store_relay('120-159', '0.00')
      zero_b = store_relay('120-159', '0.00')
      stage_relay('160-199', "2'50.00")
      stage_relay('160-199', "2'45.00", suffix: '#x')
      stage_relay('200-239', '0.00', program: nil)

      candidates = relay_candidates
      expect(candidates.pluck('id')).to contain_exactly(zero_a.id, zero_b.id)
      expect(candidates).to all(include('target_state' => 'target_conflict', 'action' => 'keep'))
      expect(candidate_of(in_other_event, candidates)).to be_nil
    end

    it 'leaves out a (program, team) group the RelayBinder could not bind (an ambiguous binding, blocked elsewhere)' do
      store_relay('160-199', "2'50.00")
      store_relay('160-199', "2'52.00")
      stage_relay('160-199', "2'40.00")
      stage_relay('160-199', "2'41.00")

      expect(relay_candidates).to be_empty
    end
  end

  describe '#discover, the stored relays left unpaired' do
    it "makes a provable duplicate of a bound staged relay a 'delete' with merge (no swimmers, or the same ones)", :aggregate_failures do
      bound = store_relay('160-199', "2'50.00", members: [0, 1, 2, 3])
      duplicate = store_relay('120-159', "2'50.00", members: [0, 1, 2, 3])
      empty_duplicate = store_relay('200-239', "2'50.00")
      staged = stage_relay('160-199', "2'50.00", members: [0, 1, 2, 3], bound:)

      candidates = relay_candidates
      [duplicate, empty_duplicate].each do |mrr|
        expect(candidate_of(mrr, candidates)).to include('target_state' => 'target_bound', 'pairing_step' => 'duplicate', 'provable_duplicate' => true,
                                                         'action' => 'delete', 'merge' => true, 'merge_target_import_key' => staged.import_key,
                                                         'target_mrr_id' => bound.id, 'reconciliation_kind' => 'duplicate')
      end
    end

    it "keeps (for review) a same-time stored relay of other swimmers: not a provable duplicate ('swimmers_differ')" do
      bound = store_relay('160-199', "2'50.00", members: [0, 1, 2, 3])
      other = store_relay('120-159', "2'50.00", members: [4, 5, 6, 7])
      stage_relay('160-199', "2'50.00", members: [0, 1, 2, 3], bound:)

      expect(candidate_of(other)).to include('target_state' => 'target_bound', 'provable_duplicate' => false, 'action' => 'keep',
                                             'review_reasons' => ['swimmers_differ'])
    end

    it "keeps an undecided stored relay ('target_conflict'): two staged relays for one stored one", :aggregate_failures do
      stored = store_relay('120-159', "3'10.00")
      first = stage_relay('160-199', "2'55.00")
      second = stage_relay('200-239', "2'59.00", program: nil)

      expect(candidate_of(stored)).to include('target_state' => 'target_conflict', 'action' => 'keep', 'merge_ambiguous' => true,
                                              'review_reasons' => ['multiple_imported_targets'],
                                              'open_import_keys' => [first.import_key, second.import_key])
      expect { described_class.validate_action_for_candidate!(candidate_of(stored), 'correct') }.to raise_error(ArgumentError, /Cannot correct MRR/)
    end

    it "keeps both undecided stored relays of one staged relay ('multiple_stored_relays')" do
      first = store_relay('120-159', "3'10.00")
      second = store_relay('200-239', "3'12.00")
      stage_relay('160-199', "2'55.00")

      candidates = relay_candidates
      expect([candidate_of(first, candidates), candidate_of(second, candidates)]).to all(include('target_state' => 'target_conflict',
                                                                                                 'review_reasons' => ['multiple_stored_relays']))
    end

    it "keeps a stored relay of a team whose staged relays are all bound ('target_missing', no review)" do
      bound = store_relay('160-199', "2'50.00")
      missing = store_relay('120-159', "3'20.00")
      stage_relay('160-199', "2'50.00", bound:)

      expect(candidate_of(missing)).to include('target_state' => 'target_missing', 'action' => 'keep', 'review_required' => false)
    end
  end

  describe '#discover, a move to the undivided category' do
    before(:each) { relay_overwrite_program('000-999') }

    it "corrects it for a crawled source too, listed for review ('category_widening')" do
      stored = store_relay('120-159', "2'50.00")
      stage_relay('000-999', "2'50.00")

      expect(candidate_of(stored)).to include('action' => 'correct', 'target_state' => 'target_unbound', 'category_widening' => true,
                                              'review_required' => true, 'review_reasons' => ['category_widening'])
    end

    it "corrects it for a result PDF source ('_meta.source' 'pdf_profile'), listed for review" do
      File.write(source_path, JSON.generate('_meta' => { 'source' => 'pdf_profile' }, 'events' => []))
      stored = store_relay('120-159', "2'50.00")
      stage_relay('000-999', "2'50.00")

      expect(candidate_of(stored)).to include('action' => 'correct', 'category_widening' => true, 'review_reasons' => ['category_widening'])
    end

    it 'corrects a move from the undivided category to a band (more precise) without review' do
      stored = store_relay('000-999', "2'50.00")
      stage_relay('160-199', "2'50.00")

      expect(candidate_of(stored)).to include('action' => 'correct', 'category_widening' => false, 'review_reasons' => [])
    end
  end

  describe '.commit_plan_for' do
    let!(:stored) { store_relay('120-159', "2'50.00") }
    let!(:bound) { store_relay('160-199', "2'45.00") }
    let!(:duplicate) { store_relay('200-239', "2'45.00") }
    let!(:staged) { stage_relay('160-199', "2'50.00", suffix: '#c') }

    before(:each) { stage_relay('160-199', "2'45.00", bound:) }

    def plan(correction_enabled:, purge_enabled:, snapshot: described_class.snapshot(relay_candidates))
      described_class.commit_plan_for(meeting_id: meeting.id, import_rows: staged_relay_rows, snapshot:, correction_enabled:, purge_enabled:)
    end

    it 'plans the corrections with correction on and the merges with purge on', :aggregate_failures do
      result = plan(correction_enabled: true, purge_enabled: true)

      expect(result['reassign_targets'].keys).to eq([stored.id])
      expect(result['reassign_targets'][stored.id]).to include('import_key' => staged.import_key, 'program_key' => '1-S4X50SL-160-199-F',
                                                               'from_program_id' => relay_overwrite_program('120-159').id, 'team_change' => false)
      expect(result['merge_targets'].keys).to eq([duplicate.id])
      expect(result['merge_targets'][duplicate.id]).to include('target_mrr_id' => bound.id)
      expect(result['delete_ids']).to be_empty
    end

    it 'plans nothing for a mode that is off (inert review state)' do
      expect(plan(correction_enabled: false, purge_enabled: false)).to eq('delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {})
    end

    it 'refuses a snapshot whose target changed since it was stored (stale)' do
      snapshot = described_class.snapshot(relay_candidates)
      staged.update!(seconds: 51)

      expect { plan(correction_enabled: true, purge_enabled: false, snapshot:) }.to raise_error(ArgumentError, /Stale relay-result overwrite/)
    end
  end

  describe '.program_key_parts' do
    it 'reads a relay category holding a dash' do
      expect(described_class.program_key_parts('2-M4X50SL-120-159-X')).to eq([2, 'M4X50SL', '120-159', 'X'])
    end
  end
end
