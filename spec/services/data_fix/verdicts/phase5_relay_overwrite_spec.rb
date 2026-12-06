# frozen_string_literal: true

require 'rails_helper'

# The relay overwrite block in the Phase 5 verdict (plan phase C3: '_meta.relay_result_overwrite', read through
# DataFix::Verdicts::RelayOverwriteReport). The candidates are written as the reconciler stores them (only the keys the
# verdict reads).
RSpec.describe DataFix::Verdicts::Phase5 do
  let(:tmp_dir) { Dir.mktmpdir('verdict5-relay-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }
  let(:clean_preflight) { Import::CommitPreflight::Result.new(errors: [], warnings: []) }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  before(:each) do
    allow(Import::CommitPreflight).to receive(:new).and_return(instance_double(Import::CommitPreflight, call: clean_preflight))
    allow(DataFix::IssueDetector).to receive(:detect_programs_with_issues).and_return([])
  end

  # +keys+: :target (the import key it targets), :same_time and :open (import keys).
  def candidate(id, action, state, **keys)
    { 'id' => id, 'action' => action, 'merge' => false, 'target_state' => state, 'merge_target_import_key' => keys[:target],
      'meeting_program_key' => '1-S4X50SL-120-159-F', 'team_name' => 'NUOTO ALFA', 'team_id' => 7, 'timing' => "2'50\"00",
      'same_time_import_keys' => keys.fetch(:same_time, []), 'open_import_keys' => keys.fetch(:open, []),
      'review_required' => state == 'target_conflict' }
  end

  def verdict_for(candidates, correction: true, purge: false)
    block = { 'correction_enabled' => correction, 'purge_enabled' => purge,
              'snapshot' => { 'version' => DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION, 'candidates' => candidates } }
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!({ '_meta' => { DataFix::OverwriteMetadata::RELAY_META_KEY => block },
                                                                  'name' => 'phase5', 'programs' => [] })
    GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'verdict5-relay-mir', phase_file_path: pipeline.source_path, swimmer_key: 'X|Y|1980')
    described_class.new(pipeline.reload!).call
  end

  def issue(verdict, code) = verdict.issues.find { |row| row['code'] == code }

  it 'reviews the moves that act and counts them; the default deletions are an info line while Purge is off', :aggregate_failures do
    verdict = verdict_for([candidate(1, 'correct', 'target_unbound', target: 'k1', same_time: ['k1']), candidate(2, 'delete', 'target_bound', target: 'k9')])

    expect(verdict).to be_review
    expect(issue(verdict, 'relay_overwrite_selected')).to include('level' => 'review', 'count' => 1)
    expect(issue(verdict, 'relay_overwrite_deletions_inactive')).to include('level' => 'info', 'count' => 1)
    expect(issue(verdict, 'relay_overwrite_duplicate_risk')).to be_nil
    expect(verdict.counts).to include('relay_overwrite_moves' => 1, 'relay_overwrite_deletions' => 0)
  end

  it 'counts the deletions that act with Purge on' do
    verdict = verdict_for([candidate(2, 'delete', 'target_bound', target: 'k9')], purge: true)

    expect([issue(verdict, 'relay_overwrite_deletions_inactive'), verdict.counts['relay_overwrite_deletions']]).to eq([nil, 1])
  end

  it 'reviews the corrections marked while Correction is off, and the relay then created beside its stored twin', :aggregate_failures do
    verdict = verdict_for([candidate(1, 'correct', 'target_unbound', target: 'k1', same_time: ['k1'])], correction: false)

    expect(issue(verdict, 'relay_overwrite_correction_inactive')).to include('level' => 'review', 'count' => 1)
    expect(issue(verdict, 'relay_overwrite_duplicate_risk')).to include('count' => 1, 'details' => [
                                                                          "1-S4X50SL-120-159-F NUOTO ALFA 2'50\"00 (MRR 1), correct: staged k1 created beside it"
                                                                        ])
  end

  it "reviews a kept stored relay whose same-time staged twin is created (the operator's 'keep', or a less precise category)" do
    verdict = verdict_for([candidate(1, 'keep', 'target_unbound', target: 'k1', same_time: ['k1'])])

    expect(issue(verdict, 'relay_overwrite_duplicate_risk')).to include('level' => 'review', 'count' => 1)
  end

  it "does not list a same-time staged relay that another stored relay's correction takes" do
    verdict = verdict_for([candidate(1, 'correct', 'target_unbound', target: 'k1', same_time: %w[k1 k2]),
                           candidate(2, 'correct', 'target_unbound', target: 'k2', same_time: %w[k1 k2])])

    expect(issue(verdict, 'relay_overwrite_duplicate_risk')).to be_nil
  end

  it 'reviews the undecided stored relays with their open staged relays' do
    verdict = verdict_for([candidate(3, 'keep', 'target_conflict', open: %w[k4 k5])])

    expect(issue(verdict, 'relay_overwrite_undecided')).to include('level' => 'review', 'count' => 1,
                                                                   'details' => ["1-S4X50SL-120-159-F NUOTO ALFA 2'50\"00 (MRR 3): staged k4, k5"])
  end

  it 'adds nothing without a relay block' do
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!({ '_meta' => {}, 'name' => 'phase5', 'programs' => [] })
    GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'verdict5-relay-mir', phase_file_path: pipeline.source_path, swimmer_key: 'X|Y|1980')
    verdict = described_class.new(pipeline.reload!).call

    expect(verdict.issues.pluck('code').grep(/relay_overwrite/)).to be_empty
  end

  it 'has a text for every relay overwrite issue and preflight code, in both locales' do
    codes = %w[relay_overwrite_selected relay_overwrite_correction_inactive relay_overwrite_deletions_inactive relay_overwrite_undecided
               relay_overwrite_duplicate_risk preflight_relay_overwrite_snapshot_invalid preflight_relay_overwrite_snapshot_outdated
               preflight_relay_overwrite_deletions_referenced preflight_relay_overwrite_review_required preflight_relay_overwrite_purge_inactive]
    %i[en it].each do |locale|
      codes.each { |code| expect(I18n.exists?("data_fix.verdicts.issues.#{code}", locale)).to be(true), "#{locale}: #{code}" }
    end
  end
end
