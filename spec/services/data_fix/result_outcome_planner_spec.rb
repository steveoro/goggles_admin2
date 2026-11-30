# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::ResultOutcomePlanner do
  let(:source_path) { "/tmp/outcome-planner-#{SecureRandom.hex(4)}.json" }
  let(:row) do
    GogglesDb::DataImportMeetingIndividualResult.create!(
      import_key: 'target-import', phase_file_path: source_path,
      meeting_program_key: '1-50SL-M30-M', swimmer_id: 1, team_id: 1,
      minutes: 0, seconds: 30, hundredths: 0
    )
  end
  let(:base_candidate) do
    {
      'id' => 900, 'meeting_program_key' => '1-50SL-M25-M', 'merge_target_import_key' => row.import_key,
      'merge_target_program_key' => row.meeting_program_key, 'merge_target_timing_exact' => true,
      'selected' => true, 'merge' => false
    }
  end

  before(:each) { row }

  def planner_for(candidate, overwrite_enabled: true, **modes)
    reconciler = instance_double(DataFix::IndividualResultOverwriteReconciler, discover: [candidate])
    allow(DataFix::IndividualResultOverwriteReconciler).to receive(:new).and_return(reconciler)
    described_class.new(source_path:, meeting_id: 1, season_id: 1, overwrite_enabled:, overwrite_candidates: [candidate], **modes)
  end

  def ignored_correction_warning = I18n.t('data_import.data_fix.outcome_warning_ignored_correction', mir_id: 900)

  it 'explains an unbound correct-category row as an in-place reassignment' do
    planner = planner_for(base_candidate.merge('merge_target_state' => 'target_unbound'))

    expect(planner.outcome_for(row.import_key)).to include('outcome' => 'reassign', 'source_mir_id' => 900)
    expect(planner.candidate_outcomes[900]).to eq(:candidate_reassign)
    expect(planner.counts[:physical_creates]).to eq(0)
    expect(planner.counts[:net_mir_delta]).to eq(0)
  end

  it 'explains a true merge target only when merge is selected' do
    planner = planner_for(base_candidate.merge('merge_target_state' => 'target_bound', 'merge' => true))

    expect(planner.outcome_for(row.import_key)['outcome']).to eq('merge_target')
    expect(planner.candidate_outcomes[900]).to eq(:candidate_merge)
  end

  it 'counts a bound-target replacement as a create when merge is off' do
    planner = planner_for(base_candidate.merge('merge_target_state' => 'target_bound', 'merge' => false))

    expect(planner.outcome_for(row.import_key)['outcome']).to eq('create')
    expect(planner.counts[:physical_creates]).to eq(1)
    expect(planner.counts[:net_mir_delta]).to eq(0) # one create, one plain deletion
  end

  it 'marks ignored reconciliation rows as duplicate risk' do
    ignored = base_candidate.merge('merge_target_state' => 'target_unbound', 'selected' => false)
    planner = planner_for(ignored)

    expect(planner.outcome_for(row.import_key)['outcome']).to eq('duplicate_risk')
    expect(planner.warnings).to include(ignored_correction_warning)
  end

  context 'with a real merge pair (target_bound: the imported row is bound to the existing correct-program MIR)' do
    let(:bound_candidate) { base_candidate.merge('target_state' => 'target_bound', 'selected' => false, 'action' => 'keep') }

    before(:each) { row.update!(meeting_individual_result_id: 123_456_789) }

    it 'does not warn that a replacement will be created when the wrong-category MIR is kept' do
      planner = planner_for(bound_candidate)

      expect(planner.outcome_for(row.import_key)['outcome']).to eq('no_change')
      expect(planner.counts[:physical_creates]).to eq(0)
      expect(planner.warnings).not_to include(ignored_correction_warning)
      expect(planner.warnings).to include(I18n.t('data_import.data_fix.outcome_warning_kept_merge_pairs', count: 1))
    end

    it 'creates nothing when the wrong-category MIR is purged without a lap merge' do
      planner = planner_for(bound_candidate.merge('action' => 'delete', 'merge' => false))

      expect(planner.outcome_for(row.import_key)).to include('outcome' => 'no_change', 'source_mir_id' => 900)
      expect(planner.candidate_outcomes[900]).to eq(:candidate_delete)
      expect(planner.counts[:physical_creates]).to eq(0)
      expect(planner.counts[:net_mir_delta]).to eq(-1)
      expect(planner.warnings).not_to include(I18n.t('data_import.data_fix.outcome_warning_kept_merge_pairs', count: 1))
    end
  end

  it 'does not warn about a created replacement for a kept conflicted candidate' do
    planner = planner_for(base_candidate.merge('target_state' => 'target_conflict', 'selected' => false, 'action' => 'keep'))

    expect(planner.warnings).not_to include(ignored_correction_warning)
    expect(planner.warnings).to include(I18n.t('data_import.data_fix.outcome_warning_review_required', count: 1))
  end

  it 'counts the correct and delete actions set while their mode is off as inactive' do
    correction = planner_for(base_candidate.merge('target_state' => 'target_unbound', 'action' => 'correct'),
                             correction_enabled: false, purge_enabled: false)
    deletion = planner_for(base_candidate.merge('target_state' => 'target_missing', 'action' => 'delete'),
                           correction_enabled: true, purge_enabled: false)

    expect(correction.candidate_outcomes[900]).to eq(:candidate_correction_inactive)
    expect(correction.counts[:candidate_correction_inactive]).to eq(1)
    expect(correction.warnings).to include(ignored_correction_warning)
    expect(deletion.candidate_outcomes[900]).to eq(:candidate_delete_inactive)
    expect(deletion.counts[:candidate_delete_inactive]).to eq(1)
  end

  # 0.10.111: a result whose team changes (the meeting 20144 re-import) is visible before the commit.
  describe 'team changes' do
    let(:new_team_key) { 'Ita 12001 ssd' }
    let(:team_names) { { new_team_key => 'ITA 12001 SSD' } }
    let(:new_team_label) { "ITA 12001 SSD (#{I18n.t('data_import.data_fix.new_team_label')})" }

    def planner_with(candidates: [], **options)
      reconciler = instance_double(DataFix::IndividualResultOverwriteReconciler, discover: candidates)
      allow(DataFix::IndividualResultOverwriteReconciler).to receive(:new).and_return(reconciler)
      described_class.new(source_path:, meeting_id: 1, season_id: 1, overwrite_enabled: true, overwrite_candidates: candidates, **options)
    end

    def team_name(team) = team.editable_name.presence || team.name

    # A staged row bound to +mir+ with the same compared values (equal timings, points and rank).
    def staged_copy_of(mir, **attributes)
      compared = described_class::COMPARED_COLUMNS.to_h { |column| [column.to_sym, mir.public_send(column)] }
      GogglesDb::DataImportMeetingIndividualResult.create!(
        import_key: "team-change-#{SecureRandom.hex(4)}", phase_file_path: source_path, meeting_program_key: '1-50SL-M30-M',
        meeting_individual_result_id: mir.id, swimmer_id: mir.swimmer_id, **compared, **attributes
      )
    end

    it 'updates a bound result whose team changes to an existing team, even with equal timings' do
      mir = FactoryBot.create(:meeting_individual_result)
      target = FactoryBot.create(:team)
      staged = staged_copy_of(mir, team_id: target.id, team_key: 'Target key')

      planner = planner_with
      expect(planner.outcome_for(staged.import_key)).to include(
        'outcome' => 'update', 'meeting_individual_result_id' => mir.id,
        'team_change' => { 'from_team_id' => mir.team_id, 'from_team_name' => team_name(mir.team), 'to_team_id' => target.id,
                           'to_team_name' => team_name(target), 'to_team_label' => team_name(target) }
      )
      expect(planner.counts).to include(team_changes: 1, update: 1)
      expect(planner.counts[:no_change]).to eq(0)
    end

    it 'updates a bound result moving to a new team (nil team id), named after its Phase 2 team' do
      mir = FactoryBot.create(:meeting_individual_result)
      staged = staged_copy_of(mir, team_id: nil, team_key: new_team_key)

      outcome = planner_with(team_name_by_key: team_names).outcome_for(staged.import_key)
      expect(outcome).to include('outcome' => 'update')
      expect(outcome['team_change']).to eq('from_team_id' => mir.team_id, 'from_team_name' => team_name(mir.team), 'to_team_id' => nil,
                                           'to_team_name' => 'ITA 12001 SSD', 'to_team_label' => new_team_label)
      # (without the Phase 2 names: the team key)
      expect(planner_with.outcome_for(staged.import_key).dig('team_change', 'to_team_name')).to eq(new_team_key)
    end

    it 'leaves a bound result on the same team with equal values unchanged, without a team change' do
      mir = FactoryBot.create(:meeting_individual_result)
      staged = staged_copy_of(mir, team_id: mir.team_id, team_key: 'Same team')

      planner = planner_with
      expect(planner.outcome_for(staged.import_key)).to include('outcome' => 'no_change')
      expect(planner.outcome_for(staged.import_key)).not_to have_key('team_change')
      expect(planner.counts[:team_changes]).to eq(0)
    end

    it 'carries the team change of an in-place reassignment across teams' do
      row.update!(team_id: nil, team_key: new_team_key)
      candidate = base_candidate.merge('merge_target_state' => 'target_unbound', 'action' => 'correct', 'team_change' => true,
                                       'team_id' => 77, 'team_name' => 'Vita ssd', 'merge_target_team_id' => nil,
                                       'merge_target_team_key' => new_team_key)

      planner = planner_with(candidates: [candidate], team_name_by_key: team_names)
      expect(planner.outcome_for(row.import_key)).to include(
        'outcome' => 'reassign', 'source_mir_id' => 900,
        'team_change' => { 'from_team_id' => 77, 'from_team_name' => 'Vita ssd', 'to_team_id' => nil, 'to_team_name' => 'ITA 12001 SSD',
                           'to_team_label' => new_team_label }
      )
      expect(planner.counts).to include(team_changes: 1, candidate_reassign: 1)
    end

    it 'gives no team change to a reassignment on the same team' do
      planner = planner_with(candidates: [base_candidate.merge('merge_target_state' => 'target_unbound', 'action' => 'correct', 'team_change' => false)])
      expect(planner.outcome_for(row.import_key)).to include('outcome' => 'reassign')
      expect(planner.outcome_for(row.import_key)).not_to have_key('team_change')
      expect(planner.counts[:team_changes]).to eq(0)
    end

    it 'reads the team names of the team changes in batch (as many team queries for 1 change as for 3)' do
      add_changes = lambda do |count|
        FactoryBot.create_list(:meeting_individual_result, count).each do |mir|
          target = FactoryBot.create(:team)
          staged_copy_of(mir, team_id: target.id, team_key: "Key #{target.id}")
        end
      end
      team_queries = -> { primary_db_statements { planner_with }.grep(/FROM `teams`/).size }

      add_changes.call(1)
      single = team_queries.call
      add_changes.call(2)
      expect(planner_with.counts[:team_changes]).to eq(3)
      expect(team_queries.call).to eq(single)
    end

    it 'counts the badge moves and the new badges of the badge team changes (effective action)' do
      detections = { 'a|t' => { 'action' => 'move' }, 'b|t' => { 'action' => 'create' }, 'c|t' => { 'action' => 'move' } }

      expect(planner_with(badge_team_changes: detections).counts).to include(badge_moves: 2, badge_team_change_creates: 1)
      expect(planner_with.counts).to include(badge_moves: 0, badge_team_change_creates: 0, team_changes: 0)
    end
  end
end
