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
end
