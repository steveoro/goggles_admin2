# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::IndividualResultOverwriteReconciler do
  let(:swimmer_id) { 39_198 }
  let(:team_id) { 42 }
  let(:import_program_key) { '1-50SL-M60-M' }
  let(:imported_timing) { Timing.new(minutes: 0, seconds: 36, hundredths: 5) }
  let(:import_rows) do
    [
      instance_double(
        GogglesDb::DataImportMeetingIndividualResult,
        swimmer_id: swimmer_id, team_id: team_id, team_key: 'SAN MARINO MASTER', meeting_program_id: 100,
        meeting_program_key: import_program_key, meeting_individual_result_id: nil,
        import_key: 'import-target', to_timing: imported_timing,
        minutes: 0, seconds: 36, hundredths: 5, disqualified: false, phase_file_path: '/tmp/source.json'
      )
    ]
  end
  let(:scope) { instance_double(ActiveRecord::Relation) }
  let(:swimmer) { instance_double(GogglesDb::Swimmer, complete_name: 'Guerra Cristiano', year_of_birth: 1970) }
  let(:team) { instance_double(GogglesDb::Team, editable_name: 'SAN MARINO MASTER', name: 'SAN MARINO MASTER') }
  let(:event_type) { instance_double(GogglesDb::EventType, code: '50SL') }
  let(:session) { instance_double(GogglesDb::MeetingSession, session_order: 1) }
  let(:event) { instance_double(GogglesDb::MeetingEvent, event_type: event_type, meeting_session: session) }
  let(:category) { instance_double(GogglesDb::CategoryType, code: 'M55') }
  let(:gender) { instance_double(GogglesDb::GenderType, code: 'M') }
  let(:program) { instance_double(GogglesDb::MeetingProgram, meeting_event: event, category_type: category, gender_type: gender) }
  let(:candidate) do
    instance_double(
      GogglesDb::MeetingIndividualResult,
      id: 900, meeting_program_id: 200, swimmer_id: swimmer_id, team_id: team_id, rank: 3,
      minutes: 0, seconds: 36, hundredths: 5, disqualified: false, disqualification_notes: nil,
      swimmer: swimmer, team: team, meeting_program: program, laps: [], to_timing: '36.05'
    )
  end

  before(:each) do
    allow(GogglesDb::MeetingIndividualResult).to receive(:joins).and_return(scope)
    allow(scope).to receive_messages(where: scope, includes: [candidate])
    allow(GogglesDb::DataImportLap).to receive(:where).and_return(double(count: 0))
  end

  describe '#discover' do
    it 'finds an exact category correction that can be reassigned in place' do
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result).to include(
        'id' => 900,
        'reconciliation_kind' => 'category_correction_exact',
        'target_state' => 'target_unbound',
        'merge_target_import_key' => 'import-target',
        'merge_target_program_key' => import_program_key,
        'merge_target_timing_exact' => true
      )
      expect(result['merge']).to be(false) # merge is meaningful only when the correct target already exists
    end

    it 'defaults a safe correction to correct in place' do
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first
      expect(result['action']).to eq('correct')
    end

    it 'defaults a timing red-flag correction to correct while keeping it review-listed' do
      allow(import_rows.first).to receive(:to_timing).and_return(Timing.new(minutes: 0, seconds: 39, hundredths: 6))
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result['review_required']).to be(true)
      expect(result['review_reasons']).to include('timing_delta')
      expect(result['action']).to eq('correct')
    end

    it 'does not pair a row from another event even with identical timing' do
      allow(import_rows.first).to receive(:meeting_program_key).and_return('1-100SL-M60-M')
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result['merge_target_import_key']).to be_nil
      expect(result['reconciliation_kind']).to eq('absent')
    end

    it 'pairs a row from another gender as a gender change, corrected in place by default' do
      allow(import_rows.first).to receive(:meeting_program_key).and_return('1-50SL-M60-F')
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result).to include('merge_target_import_key' => 'import-target', 'merge_target_program_key' => '1-50SL-M60-F',
                                'target_state' => 'target_unbound', 'action' => 'correct', 'review_required' => true)
      expect(result['review_reasons']).to include('gender_change')
    end

    it 'classifies a unique timing-change pair as a reassignment with lap replacement' do
      allow(import_rows.first).to receive(:to_timing).and_return(Timing.new(minutes: 0, seconds: 37, hundredths: 0))
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result['reconciliation_kind']).to eq('category_correction_timing_change')
      expect(result['merge_target_timing_exact']).to be(false)
    end

    it 'marks duplicate same-identity imported rows as ambiguous' do
      second = instance_double(
        GogglesDb::DataImportMeetingIndividualResult,
        swimmer_id: swimmer_id, team_id: team_id, team_key: 'SAN MARINO MASTER', meeting_program_id: 101,
        meeting_program_key: '1-50SL-M65-M', meeting_individual_result_id: nil,
        import_key: 'import-target-2', to_timing: imported_timing,
        minutes: 0, seconds: 36, hundredths: 5, disqualified: false, phase_file_path: '/tmp/source.json'
      )
      result = described_class.new(meeting_id: 19_854, import_rows: import_rows + [second]).discover.first

      expect(result['merge_ambiguous']).to be(true)
      expect(result['reconciliation_kind']).to eq('ambiguous')
    end

    it 'corrects a zero timing candidate with an unbound target by default, listed as an outcome change' do
      allow(candidate).to receive_messages(seconds: 0, hundredths: 0)
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result['action']).to eq('correct')
      expect(result['review_reasons']).to include('outcome_change')
    end

    it 'corrects a disqualified candidate with an unbound target by default, listed as an outcome change' do
      allow(candidate).to receive_messages(disqualified: true)
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result['action']).to eq('correct')
      expect(result['review_reasons']).to include('outcome_change')
    end

    it 'does not select an existing result whose program is imported' do
      allow(candidate).to receive(:meeting_program_id).and_return(100)
      expect(described_class.new(meeting_id: 19_854, import_rows:).discover).to be_empty
    end

    it 'uses stable swimmer/team IDs even when the imported program does not exist yet' do
      allow(import_rows.first).to receive(:meeting_program_id).and_return(nil)
      result = described_class.new(meeting_id: 19_854, import_rows:).discover

      expect(result.pluck('id')).to include(900)
    end

    it 'records the target team key and no team change for a correction on the same team' do
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result).to include('team_change' => false, 'merge_target_team_key' => 'SAN MARINO MASTER', 'merge_target_team_id' => team_id)
      expect(result['review_reasons']).not_to include('team_change')
    end

    it 'pairs a target staged on a new team (nil team id) as a team change, still corrected in place by default' do
      allow(import_rows.first).to receive_messages(team_id: nil, team_key: 'Ita 12001 ssd')
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result).to include('id' => 900, 'team_change' => true, 'merge_target_team_key' => 'Ita 12001 ssd', 'merge_target_team_id' => nil,
                                'target_state' => 'target_unbound', 'action' => 'correct', 'review_required' => true)
      expect(result['review_reasons']).to eq(['team_change'])
    end

    it 'skips an existing result already bound by a staged row of this source' do
      allow(import_rows.first).to receive_messages(meeting_individual_result_id: 900, meeting_program_key: '1-100SL-M60-M')
      expect(described_class.new(meeting_id: 19_854, import_rows:).discover).to be_empty
    end

    it 'never treats a staged row without a swimmer id as represented' do
      allow(import_rows.first).to receive(:swimmer_id).and_return(nil)
      expect(described_class.new(meeting_id: 19_854, import_rows:).discover).to be_empty
    end

    it 'records no target team for a candidate without a target' do
      allow(import_rows.first).to receive_messages(team_id: nil, meeting_program_key: '1-100SL-M60-M')
      result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

      expect(result).to include('reconciliation_kind' => 'absent', 'team_change' => false, 'merge_target_team_key' => nil)
    end

    context 'when the correct-program MIR already exists' do
      let(:correct_category) { instance_double(GogglesDb::CategoryType, code: 'M60') }
      let(:correct_program) do
        instance_double(GogglesDb::MeetingProgram, meeting_event: event, category_type: correct_category, gender_type: gender)
      end
      let(:correct_mir) do
        instance_double(GogglesDb::MeetingIndividualResult, id: 950, meeting_program_id: 100, swimmer_id: swimmer_id,
                                                            team_id: team_id, meeting_program: correct_program)
      end

      before(:each) { allow(scope).to receive(:includes).and_return([candidate, correct_mir]) }

      it 'does not flag the target row bound by Phase 5 to that same MIR' do
        allow(import_rows.first).to receive(:meeting_individual_result_id).and_return(950)
        result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

        expect(result).to include('target_state' => 'target_bound', 'target_mir_id' => 950, 'target_prebound' => false)
        expect(result['review_reasons']).not_to include('inconsistent_target_binding')
      end

      it 'flags a target row bound to a different MIR' do
        allow(import_rows.first).to receive(:meeting_individual_result_id).and_return(777)
        result = described_class.new(meeting_id: 19_854, import_rows:).discover.first

        expect(result['target_prebound']).to be(true)
        expect(result['review_reasons']).to include('inconsistent_target_binding')
      end
    end
  end

  # The incident of meeting 20144: the swimmer's results were first imported on a wrong team; the authoritative
  # re-import puts the swimmer on a new team (nil id until the commit), in a corrected category.
  describe '#discover across teams (real rows, real discovery query)' do
    let(:old_mir) do
      FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 40, hundredths: 10, rank: 2, disqualification_code_type: nil)
    end
    let(:old_program) { old_mir.meeting_program }
    let(:event) { old_program.meeting_event }
    let(:session) { event.meeting_session }
    let(:new_category) { GogglesDb::CategoryType.eventable.individuals.where.not(code: old_program.category_type.code).first }
    let(:new_program) do
      FactoryBot.create(:meeting_program_individual, meeting_event: event, gender_type: old_program.gender_type, category_type: new_category)
    end

    before(:each) do
      allow(GogglesDb::MeetingIndividualResult).to receive(:joins).and_call_original
      allow(GogglesDb::DataImportLap).to receive(:where).and_call_original
    end

    def source_path = '/tmp/reconciler-spec/262/team-change-lt4.json'
    def old_team_id = old_mir.team_id

    def program_key_for(program, meeting_event: event)
      [meeting_event.meeting_session.session_order, meeting_event.event_type.code, program.category_type.code, program.gender_type.code].join('-')
    end

    def stage_target!(team_id: nil, team_key: 'Ita 12001 ssd', mir_id: nil, program: new_program)
      GogglesDb::DataImportMeetingIndividualResult.create!(
        import_key: "#{program_key_for(program)}/team-change-target", phase_file_path: source_path,
        swimmer_id: old_mir.swimmer_id, team_id:, team_key:, swimmer_key: 'F|LO PINTO|X|2006|Ita 12001 ssd',
        meeting_program_id: program.id, meeting_program_key: program_key_for(program), meeting_individual_result_id: mir_id,
        rank: 1, minutes: 0, seconds: 40, hundredths: 10
      )
    end

    # Another existing result of the swimmer, on +team+.
    def add_mir(program:, team:)
      FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer: old_mir.swimmer, badge: old_mir.badge, team:,
                                                    team_affiliation: old_mir.team_affiliation, disqualification_code_type: nil)
    end

    def discover(rows)
      described_class.new(meeting_id: session.meeting_id, import_rows: rows).discover
    end

    it 'pairs the result on the old team (other category, same event) with the target on a new team: a team change corrected in place' do
      candidates = discover([stage_target!])

      expect(candidates.size).to eq(1)
      expect(candidates.first).to include(
        'id' => old_mir.id, 'team_id' => old_team_id, 'reconciliation_kind' => 'category_correction_exact',
        'target_state' => 'target_unbound', 'action' => 'correct', 'team_change' => true,
        'merge_target_team_key' => 'Ita 12001 ssd', 'merge_target_team_id' => nil, 'merge_target_program_key' => program_key_for(new_program)
      )
      expect(candidates.first['review_reasons']).to include('team_change')
    end

    it 'plans the in-place correction with the team change, the target team key and the old team' do
      rows = [stage_target!]
      snapshot = described_class.snapshot(discover(rows))
      plan = described_class.commit_plan_for(meeting_id: session.meeting_id, import_rows: rows, snapshot:)

      expect(plan['reassign_targets'][old_mir.id]).to include('team_id' => nil, 'team_key' => 'Ita 12001 ssd', 'team_change' => true,
                                                              'from_team_id' => old_team_id, 'target_state' => 'target_unbound')
    end

    it 'never lists the same-program result bound by the second pass, and finds it as the correct-program result of the target' do
      bound = add_mir(program: new_program, team: old_mir.team)
      candidates = discover([stage_target!(mir_id: bound.id)])

      expect(candidates.pluck('id')).to eq([old_mir.id])
      expect(candidates.first).to include('target_state' => 'target_bound', 'target_mir_id' => bound.id, 'target_prebound' => false,
                                          'correct_result_count' => 1, 'team_change' => true)
    end

    it 'fails closed (conflict) when the correct program holds results of the swimmer on two teams' do
      add_mir(program: new_program, team: old_mir.team)
      add_mir(program: new_program, team: FactoryBot.create(:team))
      candidates = discover([stage_target!])

      expect(candidates.pluck('id')).to eq([old_mir.id]) # (the program of the target is imported: its results are no candidates)
      expect(candidates.first).to include('target_state' => 'target_conflict', 'correct_result_count' => 2, 'action' => 'keep')
    end

    it 'lists a result on the old team in an event missing from the import as absent' do
      other_type = GogglesDb::EventsByPoolType.eventable.individuals.for_pool_type(session.pool_type)
                                              .map(&:event_type).find { |type| type.id != event.event_type_id }
      other_event = FactoryBot.create(:meeting_event_individual, meeting_session: session, event_type: other_type)
      other_program = FactoryBot.create(:meeting_program_individual, meeting_event: other_event, gender_type: old_program.gender_type)
      absent = add_mir(program: other_program, team: old_mir.team)

      candidates = discover([stage_target!]).index_by { |candidate| candidate['id'] }

      expect(candidates.keys).to contain_exactly(old_mir.id, absent.id)
      expect(candidates[absent.id]).to include('reconciliation_kind' => 'absent', 'target_state' => 'target_missing', 'action' => 'keep',
                                               'team_change' => false, 'merge_target_team_key' => nil, 'team_id' => old_team_id)
    end

    it 'leaves out the results of the other swimmers of the meeting' do
      FactoryBot.create(:meeting_individual_result, meeting_program: old_program, disqualification_code_type: nil)
      expect(discover([stage_target!]).pluck('id')).to eq([old_mir.id])
    end
  end

  # (plain v4 candidate hashes: the bulk/per-row rules don't need a discovery)
  def plain_candidate(id, action:, target_state:, review_required: false)
    { 'id' => id, 'meeting_program_id' => 200 + id, 'swimmer_id' => swimmer_id, 'team_id' => team_id,
      'minutes' => 1, 'seconds' => 0, 'hundredths' => 0, 'target_state' => target_state, 'action' => action,
      'merge' => false, 'review_required' => review_required, 'review_reasons' => [] }
  end

  def v4_snapshot(*candidates)
    { 'version' => described_class::SNAPSHOT_VERSION, 'candidates' => candidates }
  end

  def actions_of(snapshot)
    snapshot['candidates'].to_h { |entry| [entry['id'], entry['action']] }
  end

  describe '.apply_bulk_operation' do
    it 'reports the rows whose action changed' do
      _snapshot, changes = described_class.apply_bulk_operation(
        snapshot: v4_snapshot(plain_candidate(1, action: 'keep', target_state: 'target_missing'),
                              plain_candidate(2, action: 'delete', target_state: 'target_missing')),
        operation: 'select_all_deletions'
      )
      expect(changes).to eq(1 => { 'action' => 'delete', 'merge' => false })
    end

    it 'reports the rows a clear operation resets' do
      _snapshot, changes = described_class.apply_bulk_operation(
        snapshot: v4_snapshot(plain_candidate(1, action: 'delete', target_state: 'target_missing'),
                              plain_candidate(2, action: 'keep', target_state: 'target_missing')),
        operation: 'clear_all_deletions'
      )
      expect(changes).to eq(1 => { 'action' => 'keep', 'merge' => false })
    end

    it 'never turns a correction into a deletion when marking every row' do
      snapshot, changes = described_class.apply_bulk_operation(
        snapshot: v4_snapshot(plain_candidate(1, action: 'correct', target_state: 'target_unbound'),
                              plain_candidate(2, action: 'keep', target_state: 'target_missing')),
        operation: 'select_all_deletions'
      )
      expect(actions_of(snapshot)).to eq(1 => 'correct', 2 => 'delete')
      expect(changes.keys).to eq([2])
    end

    it 'never turns a flagged correction into a deletion when toggling the flagged rows' do
      snapshot, = described_class.apply_bulk_operation(
        snapshot: v4_snapshot(plain_candidate(1, action: 'correct', target_state: 'target_unbound', review_required: true),
                              plain_candidate(2, action: 'keep', target_state: 'target_missing', review_required: true)),
        operation: 'toggle_flagged_deletions'
      )
      expect(actions_of(snapshot)).to eq(1 => 'correct', 2 => 'delete')
    end

    it 'skips conflicted targets when marking deletions (they fail closed)' do
      conflict = plain_candidate(1, action: 'keep', target_state: 'target_conflict')
      missing = plain_candidate(2, action: 'keep', target_state: 'target_missing', review_required: true)

      all, = described_class.apply_bulk_operation(snapshot: v4_snapshot(conflict, missing), operation: 'select_all_deletions')
      flagged, = described_class.apply_bulk_operation(snapshot: v4_snapshot(conflict, missing), operation: 'toggle_flagged_deletions')

      expect(actions_of(all)).to eq(1 => 'keep', 2 => 'delete')
      expect(actions_of(flagged)).to eq(1 => 'keep', 2 => 'delete')
    end

    it 'still clears a stored deletion of a conflicted target' do
      snapshot, changes = described_class.apply_bulk_operation(
        snapshot: v4_snapshot(plain_candidate(1, action: 'delete', target_state: 'target_conflict')),
        operation: 'toggle_flagged_deletions'
      )
      expect(actions_of(snapshot)).to eq(1 => 'keep')
      expect(changes).to eq(1 => { 'action' => 'keep', 'merge' => false })
    end
  end

  describe '.update_action' do
    it 'refuses to mark a conflicted target for deletion' do
      expect do
        described_class.update_action(snapshot: v4_snapshot(plain_candidate(1, action: 'keep', target_state: 'target_conflict')),
                                      candidate_id: 1, action: 'delete')
      end.to raise_error(ArgumentError, /Cannot delete MIR 1/)
    end

    it 'still lets the operator mark a single correction row for deletion' do
      updated = described_class.update_action(snapshot: v4_snapshot(plain_candidate(1, action: 'correct', target_state: 'target_unbound')),
                                              candidate_id: 1, action: 'delete')
      expect(actions_of(updated)).to eq(1 => 'delete')
    end

    it 'raises ArgumentError for a missing snapshot' do
      expect do
        described_class.update_action(snapshot: nil, candidate_id: 1, action: 'keep')
      end.to raise_error(ArgumentError, 'Invalid individual-result overwrite snapshot')
    end
  end

  describe '.update_selection' do
    it 'does not turn merge on for an in-place reassignment target' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      updated = described_class.update_selection(snapshot:, candidate_id: 900, selected: false)
      reselected = described_class.update_selection(snapshot: updated, candidate_id: 900, selected: true)

      expect(reselected['version']).to eq(described_class::SNAPSHOT_VERSION)
      expect(reselected['candidates'].first['merge']).to be(false)
    end
  end

  describe '.normalize_snapshot' do
    # (a current-version candidate still carrying the pre-v4 'selected' flag and no 'action')
    def legacy_flag_candidate(selected, target_state)
      { 'id' => 900, 'meeting_program_id' => 100, 'swimmer_id' => swimmer_id, 'team_id' => team_id,
        'selected' => selected, 'target_state' => target_state, 'minutes' => 1, 'seconds' => 0, 'hundredths' => 0 }
    end

    def normalized_action_of(candidate)
      described_class.normalize_snapshot('version' => described_class::SNAPSHOT_VERSION, 'candidates' => [candidate])['candidates'].first['action']
    end

    it 'keeps a candidate whose legacy flag says not selected (never marks it for deletion)' do
      expect(normalized_action_of(legacy_flag_candidate(false, 'target_missing'))).to eq('keep')
      expect(normalized_action_of(legacy_flag_candidate(false, 'target_unbound'))).to eq('keep')
    end

    it 'maps a selected legacy flag to delete, or to correct for an unbound target' do
      expect(normalized_action_of(legacy_flag_candidate(true, 'target_missing'))).to eq('delete')
      expect(normalized_action_of(legacy_flag_candidate(true, 'target_unbound'))).to eq('correct')
    end

    it 'raises ArgumentError for a snapshot that is not a Hash' do
      expect { described_class.normalize_snapshot(nil) }.to raise_error(ArgumentError, 'Invalid individual-result overwrite snapshot')
    end

    it 'raises ArgumentError for a snapshot without a candidates list' do
      expect { described_class.normalize_snapshot('version' => 4) }.to raise_error(ArgumentError, 'Invalid individual-result overwrite snapshot')
      expect do
        described_class.normalize_snapshot('version' => 4, 'candidates' => 'x')
      end.to raise_error(ArgumentError, 'Invalid individual-result overwrite snapshot')
    end

    it 'raises ArgumentError for an unsupported version' do
      expect do
        described_class.normalize_snapshot('version' => 9, 'candidates' => [])
      end.to raise_error(ArgumentError, 'Invalid individual-result overwrite snapshot')
    end

    it 'does not invent review fields for a candidate stored without them' do
      normalized = described_class.normalize_snapshot('version' => 3, 'candidates' => [legacy_flag_candidate(true, 'target_missing')])
      expect(normalized['candidates'].first.keys).not_to include('review_reasons', 'review_required')
    end

    it 'records a target state guessed for a v2 candidate' do
      v2 = legacy_flag_candidate(true, nil).except('target_state')
      normalized = described_class.normalize_snapshot('version' => 2, 'candidates' => [v2])['candidates'].first
      again = described_class.normalize_snapshot(described_class.normalize_snapshot('version' => 2, 'candidates' => [v2]))['candidates'].first

      expect(normalized).to include('target_state' => 'target_missing', 'target_state_inferred' => true)
      expect(again).to include('target_state' => 'target_missing', 'target_state_inferred' => true)
    end
  end

  describe '.update_merge_selection' do
    it 'rejects merge for a target that will be reassigned instead' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)

      expect do
        described_class.update_merge_selection(snapshot:, candidate_id: 900, merge: true)
      end.to raise_error(ArgumentError, /Cannot enable merge/)
    end
  end

  describe '.validate_snapshot!' do
    it 'accepts a current snapshot and returns candidate IDs' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      expect(described_class.validate_snapshot!(meeting_id: 19_854, import_rows:, snapshot:)).to eq([900])
    end

    it 'rejects an active candidate that is no longer present in the current discovery set' do
      snapshot = described_class.snapshot([{ 'id' => 901, 'meeting_program_id' => 200, 'swimmer_id' => swimmer_id, 'team_id' => team_id,
                                             'action' => 'delete' }])
      expect do
        described_class.validate_snapshot!(meeting_id: 19_854, import_rows:, snapshot:)
      end.to raise_error(ArgumentError, /Stale individual-result overwrite snapshot/)
    end

    it 'ignores a kept candidate that is no longer present in the current discovery set' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      snapshot['candidates'] << { 'id' => 901, 'meeting_program_id' => 200, 'swimmer_id' => swimmer_id, 'team_id' => team_id,
                                  'action' => 'keep' }

      expect(described_class.validate_snapshot!(meeting_id: 19_854, import_rows:, snapshot:)).to eq([900])
    end
  end

  describe '.commit_plan_for' do
    it 'plans an unbound exact correction as an in-place reassignment' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:)

      expect(plan['delete_ids']).to be_empty
      expect(plan['merge_targets']).to be_empty
      expect(plan['reassign_targets']).to have_key(900)
      expect(plan['reassign_targets'][900]).to include('import_key' => 'import-target', 'timing_exact' => true)
    end

    it 'plans an absent candidate as a plain deletion' do
      allow(import_rows.first).to receive(:meeting_program_key).and_return('1-100SL-M60-M')
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      snapshot = described_class.update_action(snapshot:, candidate_id: 900, action: 'delete')
      plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:, purge_enabled: true)

      expect(plan['delete_ids']).to eq([900])
      expect(plan['reassign_targets']).to be_empty
    end

    it 'does not plan deletion while purge mode is off' do
      allow(import_rows.first).to receive(:meeting_program_key).and_return('1-100SL-M60-M')
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      snapshot = described_class.update_action(snapshot:, candidate_id: 900, action: 'delete')
      plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:, purge_enabled: false)

      expect(plan['delete_ids']).to be_empty
    end

    it 'carries the target team, the team change and the source team in the reassignment target' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:)

      expect(plan['reassign_targets'][900]).to include('team_id' => team_id, 'team_key' => 'SAN MARINO MASTER', 'team_change' => false,
                                                       'from_team_id' => team_id)
    end

    it 'fails closed when the team key of a planned target changes' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      allow(import_rows.first).to receive(:team_key).and_return('Another team key')

      expect do
        described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:)
      end.to raise_error(ArgumentError, /Stale individual-result overwrite target/)
    end

    it 'fails closed when a stored correction becomes a team change' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      allow(import_rows.first).to receive(:team_id).and_return(nil)

      expect do
        described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:)
      end.to raise_error(ArgumentError, /Stale individual-result overwrite review classification/)
    end

    it 'still accepts a v4 snapshot stored before the team fields existed' do
      stored = described_class.new(meeting_id: 19_854, import_rows:).discover.map { |entry| entry.except('team_change', 'merge_target_team_key') }
      plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot: described_class.snapshot(stored))

      expect(plan['reassign_targets'].keys).to eq([900])
    end

    it 'fails closed when a planned target drifts' do
      candidates = described_class.new(meeting_id: 19_854, import_rows:).discover
      snapshot = described_class.snapshot(candidates)
      allow(import_rows.first).to receive(:import_key).and_return('drifted-target-key')

      expect do
        described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:)
      end.to raise_error(ArgumentError, /Stale individual-result overwrite target/)
    end

    it 'does not let a drifted kept candidate block the commit' do
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows:).discover)
      snapshot = described_class.update_action(snapshot:, candidate_id: 900, action: 'keep')
      allow(import_rows.first).to receive_messages(import_key: 'drifted-target-key', to_timing: Timing.new(minutes: 0, seconds: 39, hundredths: 6))

      plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:, purge_enabled: true)
      expect(plan).to eq('delete_ids' => [], 'merge_targets' => {}, 'reassign_targets' => {})
    end

    it 'fails closed on a stored deletion of a conflicted target' do
      second = instance_double(
        GogglesDb::DataImportMeetingIndividualResult,
        swimmer_id: swimmer_id, team_id: team_id, team_key: 'SAN MARINO MASTER', meeting_program_id: 101,
        meeting_program_key: '1-50SL-M65-M', meeting_individual_result_id: nil,
        import_key: 'import-target-2', to_timing: imported_timing,
        minutes: 0, seconds: 36, hundredths: 5, disqualified: false, phase_file_path: '/tmp/source.json'
      )
      rows = import_rows + [second]
      snapshot = described_class.snapshot(described_class.new(meeting_id: 19_854, import_rows: rows).discover)
      expect(snapshot['candidates'].first['target_state']).to eq('target_conflict')
      snapshot['candidates'].first['action'] = 'delete' # (as a legacy selection or a hand edit would store it)

      expect do
        described_class.commit_plan_for(meeting_id: 19_854, import_rows: rows, snapshot:, purge_enabled: true)
      end.to raise_error(ArgumentError, /Cannot delete MIR 900/)
    end

    context 'with a pre-v4 snapshot' do
      let(:v4_only_keys) do
        %w[action review_required review_reasons category_step_delta timing_delta_hundredths correct_result_count target_prebound]
      end

      it 'accepts a v3 snapshot stored before the review classification existed' do
        # (the current discovery flags the timing change, the v3 snapshot carries no review fields)
        allow(import_rows.first).to receive(:to_timing).and_return(Timing.new(minutes: 0, seconds: 39, hundredths: 6))
        v3_candidates = described_class.new(meeting_id: 19_854, import_rows:).discover.map do |entry|
          entry.except(*v4_only_keys).merge('selected' => true)
        end
        v3 = { 'version' => 3, 'candidates' => v3_candidates }

        [v3, described_class.normalize_snapshot(v3)].each do |snapshot|
          plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:)
          expect(plan['reassign_targets'].keys).to eq([900])
        end
      end

      it 'never compares a v2 target state guessed by normalization and plans with the real one' do
        v2 = { 'version' => 2, 'candidates' => [{
          'id' => 900, 'meeting_program_id' => 200, 'swimmer_id' => swimmer_id, 'team_id' => team_id,
          'minutes' => 0, 'seconds' => 36, 'hundredths' => 5, 'selected' => true, 'merge' => true,
          'merge_target_import_key' => 'import-target', 'merge_target_program_key' => import_program_key,
          'merge_target_timing' => imported_timing.to_s
        }] }

        [v2, described_class.normalize_snapshot(v2)].each do |snapshot|
          # (guessed 'target_bound', really 'target_unbound': no correct-program MIR to merge into)
          plan = described_class.commit_plan_for(meeting_id: 19_854, import_rows:, snapshot:, purge_enabled: true)
          expect(plan).to eq('delete_ids' => [900], 'merge_targets' => {}, 'reassign_targets' => {})
        end
      end
    end
  end
end
