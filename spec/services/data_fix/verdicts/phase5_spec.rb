# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::Verdicts::Phase5 do
  let(:tmp_dir) { Dir.mktmpdir('verdict5-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }
  let(:clean_preflight) { Import::CommitPreflight::Result.new(errors: [], warnings: []) }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def write_phase5(meta: {}, programs: [])
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!({ '_meta' => meta, 'name' => 'phase5', 'programs' => programs })
    pipeline.reload!
  end

  def stage_row!(import_key: 'verdict5-mir')
    GogglesDb::DataImportMeetingIndividualResult.create!(import_key:, phase_file_path: pipeline.source_path, swimmer_key: 'X|Y|1980')
  end

  before(:each) do
    allow(Import::CommitPreflight).to receive(:new).and_return(instance_double(Import::CommitPreflight, call: clean_preflight))
    allow(DataFix::IssueDetector).to receive(:detect_programs_with_issues).and_return([])
  end

  it 'is blocked when nothing is staged for a result-bearing source' do
    write_phase5
    expect(described_class.new(pipeline).call.issues.pluck('code')).to eq(['nothing_staged'])
  end

  it 'is clean with staged rows and no problem' do
    write_phase5
    stage_row!
    verdict = described_class.new(pipeline.reload!).call
    expect(verdict).to be_clean
    expect(verdict.counts).to include('results' => 1, 'new_results' => 1)
  end

  it 'is blocked by a cross-source collision, naming the other source, and by a parity gap' do
    write_phase5(meta: { 'populate' => { 'collisions_count' => 1, 'collisions' => [{ 'import_key' => 'k', 'other_source' => '/x/262/other-lt4.json' }],
                                         'parity' => { 'mismatched_programs' => ['1-50SL-M45-M: 3/4'] } } })
    stage_row!
    verdict = described_class.new(pipeline.reload!).call
    expect(verdict).to be_blocked
    collision = verdict.issues.find { |issue| issue['code'] == 'collisions' }
    expect(collision).to include('message' => 'other-lt4.json')
    expect(verdict.issues.pluck('code')).to include('parity')
  end

  describe 'the relay categories of the build (_meta.populate.relay_categories, 0.10.124)' do
    let(:report) do
      { 'printed' => 10, 'computed' => 2, 'undivided' => 0, 'unresolved' => 1, 'inconsistent' => 2, 'gender_unresolved' => 1, 'not_staged' => 2,
        'inconsistent_relays' => [
          { 'program_key' => '1-S4X50SL-120-159-F', 'team' => 'NUOTO ALFA', 'relay_name' => 'ALFA A', 'timing' => "2'01.50", 'printed' => 'M120',
            'age_sum' => 171, 'computed' => '160-199' }
        ],
        'unresolved_relays' => [
          { 'program_key' => '1-S4X50SL-?-M', 'team' => 'NUOTO BETA', 'relay_name' => 'BETA B', 'timing' => "1'59.00", 'printed' => nil,
            'age_sum' => nil, 'computed' => nil, 'reason' => 'category' },
          { 'program_key' => '1-S4X50SL-160-199-?', 'team' => 'NUOTO GAMMA', 'relay_name' => nil, 'timing' => "2'10.00", 'printed' => '160-199',
            'age_sum' => 170, 'computed' => '160-199', 'reason' => 'gender' }
        ] }
    end

    def relay_verdict(relay_report)
      write_phase5(meta: { 'populate' => { 'relay_categories' => relay_report } })
      stage_row!
      described_class.new(pipeline.reload!).call
    end

    def issue(verdict, code) = verdict.issues.find { |row| row['code'] == code }

    # (0.20.56: review, no more blocked: the commit summary asks to confirm the commit without them)
    it 'reviews the relays left out of the staging, saying why and listing them, and the inconsistent printed bands', :aggregate_failures do
      verdict = relay_verdict(report)

      expect(verdict).to be_review
      unresolved = issue(verdict, 'relay_category_unresolved')
      expect(unresolved).to include('level' => 'review', 'count' => 2)
      expect(unresolved['message']).to start_with('2 relay(s) not staged (category unknown: 1, gender unknown: 1)')
      expect(unresolved['details']).to eq(["1-S4X50SL-?-M NUOTO BETA BETA B 1'59.00 (category unknown)",
                                           "1-S4X50SL-160-199-? NUOTO GAMMA 2'10.00 (gender unknown): printed 160-199, age sum 170, computed 160-199"])
      expect(issue(verdict, 'relay_category_inconsistent')).to include(
        'level' => 'review', 'count' => 2, 'details' => ["1-S4X50SL-120-159-F NUOTO ALFA ALFA A 2'01.50: printed M120, age sum 171, computed 160-199"]
      )
    end

    it 'reviews an inconsistent printed band of a crawled source too (no PDF needed)' do
      expect(relay_verdict(report.merge('not_staged' => 0, 'unresolved_relays' => [])).issues.pluck('code', 'level'))
        .to eq([%w[relay_category_inconsistent review]])
    end

    it 'says nothing when every relay is staged and consistent' do
      expect(relay_verdict(report.merge('not_staged' => 0, 'inconsistent' => 0))).to be_clean
    end

    it 'lists the relays left out once: the preflight error saying the same is not repeated, and no parity gap is involved', :aggregate_failures do
      not_staged = Import::CommitPreflight::Result.new(errors: [{ code: 'relays_not_staged', message: '2 relay(s) left out', count: 2 }], warnings: [])
      allow(Import::CommitPreflight).to receive(:new).and_return(instance_double(Import::CommitPreflight, call: not_staged))

      verdict = relay_verdict(report.merge('inconsistent' => 0))

      expect(verdict.issues.pluck('code', 'level')).to eq([%w[relay_category_unresolved review]])
    end
  end

  # Meeting 20158: the rehearsal found "Programs with a swimmer twice"; Step 5 now blocks on it first.
  describe 'a swimmer staged twice in one program (0.20.6)' do
    def stage_mir!(program_key, swimmer_key, swimmer_id)
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: "#{program_key}/#{swimmer_key}", meeting_program_key: program_key,
                                                           phase_file_path: pipeline.source_path, swimmer_key:, swimmer_id:)
    end

    before(:each) { write_phase5 }

    it 'is blocked by two rows of one existing swimmer, naming the program and the keys' do
      stage_mir!('1-50SL-M25-M', 'M|DODARO|ANDREA|2002|T', 49_357)
      stage_mir!('1-50SL-M25-M', 'M|DODARO|MATTEO|2002|T', 49_357)
      stage_mir!('1-50RA-M25-M', 'M|DODARO|ANDREA|2002|T', 49_357)

      verdict = described_class.new(pipeline.reload!).call
      expect(verdict).to be_blocked
      expect(verdict.issues).to include(include('code' => 'swimmer_twice_in_program', 'count' => 1,
                                                'details' => ['1-50SL-M25-M: M|DODARO|ANDREA|2002|T + M|DODARO|MATTEO|2002|T']))
    end

    it 'is blocked by two rows of one new swimmer (same key, no id)' do
      stage_mir!('1-100SL-M25-M', 'M|DODARO|MATTEO|2002|T', nil)
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: '1-100SL-M25-M/M|DODARO|ANDREA|2002|T', meeting_program_key: '1-100SL-M25-M',
                                                           phase_file_path: pipeline.source_path, swimmer_key: 'M|DODARO|MATTEO|2002|T')

      expect(described_class.new(pipeline.reload!).call.issues.pluck('code')).to include('swimmer_twice_in_program')
    end

    it 'is not blocked by one swimmer in two programs, or two new swimmers in one program' do
      stage_mir!('1-50SL-M25-M', 'M|DODARO|ANDREA|2002|T', 49_357)
      stage_mir!('1-50RA-M25-M', 'M|DODARO|ANDREA|2002|T', 49_357)
      stage_mir!('1-50SL-M25-M', 'M|DODARO|MATTEO|2002|T', nil)
      stage_mir!('1-50SL-M25-M', 'M|ROSSI|MARIO|2002|T', nil)

      expect(described_class.new(pipeline.reload!).call).to be_clean
    end
  end

  it 'is blocked by staged rows matching several existing results of the same swimmer (ambiguous bindings)' do
    bindings = [{ 'meeting_program_id' => 7, 'swimmer_id' => 8, 'import_keys' => %w[k1], 'mir_ids' => [9, 10] },
                { 'meeting_program_id' => 7, 'swimmer_id' => 11, 'import_keys' => %w[k2 k3], 'mir_ids' => [12] }]
    write_phase5(meta: { 'populate' => { 'binding_version' => 2, 'ambiguous_bindings' => bindings, 'ambiguous_bindings_count' => 3 } })
    stage_row!
    verdict = described_class.new(pipeline.reload!).call

    expect(verdict).to be_blocked
    issue = verdict.issues.find { |row| row['code'] == 'ambiguous_mir_bindings' }
    expect(issue).to include('level' => 'blocked', 'count' => 3)
    expect(issue['details']).to eq(['program 7, swimmer 8: staged k1; existing MIRs 9, 10',
                                    'program 7, swimmer 11: staged k2, k3; existing MIRs 12'])
  end

  it 'is blocked by staged relays matching several existing relays of the team, and by a leg with two swimmers', :aggregate_failures do
    groups = [{ 'program_key' => '1-S4X50MI-100-119-X', 'meeting_program_id' => 7, 'team_id' => 3, 'team_key' => 'TEAM A',
                'staged' => [{ 'import_key' => 'k1', 'timing' => "2'10.00" }, { 'import_key' => 'k2', 'timing' => "2'11.00" }],
                'db' => [{ 'id' => 21, 'timing' => "2'09.00", 'swimmers' => 4 }, { 'id' => 22, 'timing' => "2'12.00", 'swimmers' => 0 }] }]
    conflicts = [{ 'meeting_relay_result_id' => 21, 'relay_order' => 2, 'mrs_ids' => [31, 32] }]
    write_phase5(meta: { 'populate' => { 'binding_version' => Import::Phase5Populator::BINDING_VERSION,
                                         'ambiguous_relay_bindings' => groups, 'ambiguous_relay_bindings_count' => 1,
                                         'relay_swimmer_conflicts' => conflicts, 'relay_swimmer_conflicts_count' => 1 } })
    stage_row!
    verdict = described_class.new(pipeline.reload!).call

    expect(verdict).to be_blocked
    ambiguous = verdict.issues.find { |row| row['code'] == 'ambiguous_relay_bindings' }
    expect(ambiguous).to include('level' => 'blocked', 'count' => 1)
    expect(ambiguous['details']).to eq(["1-S4X50MI-100-119-X TEAM A (program 7, team 3): staged k1 2'10.00, k2 2'11.00; " \
                                        "existing MRRs 21 2'09.00 (4 swimmers), 22 2'12.00 (0 swimmers)"])
    conflict = verdict.issues.find { |row| row['code'] == 'relay_swimmer_conflicts' }
    expect(conflict).to include('level' => 'blocked', 'count' => 1)
    expect(conflict['details']).to eq(['relay 21, leg 2: existing MRS 31, 32'])
  end

  it 'is not blocked when no binding is ambiguous' do
    write_phase5(meta: { 'populate' => { 'binding_version' => 2, 'ambiguous_bindings' => [], 'ambiguous_bindings_count' => 0 } })
    stage_row!
    expect(described_class.new(pipeline.reload!).call).to be_clean
  end

  it 'is blocked by the IssueDetector programs and by preflight errors' do
    write_phase5(programs: [{ 'session_order' => 1 }])
    stage_row!
    allow(DataFix::IssueDetector).to receive(:detect_programs_with_issues).and_return([{}])
    failing = Import::CommitPreflight::Result.new(errors: [{ code: 'existing_team_name', message: 'x', count: 2 }], warnings: [])
    allow(Import::CommitPreflight).to receive(:new).and_return(instance_double(Import::CommitPreflight, call: failing))
    expect(described_class.new(pipeline.reload!).call.issues.pluck('code')).to contain_exactly('result_issues', 'preflight_existing_team_name')
  end

  it 'asks for a review of an overwrite selection and of partial duplicates' do
    write_phase5(meta: { 'individual_result_overwrite' => { 'enabled' => true, 'purge_enabled' => true,
                                                            'snapshot' => { 'candidates' => [{ 'id' => 1, 'selected' => true }] } },
                         'populate' => { 'auto_verify' => { 'partial' => ['k1'], 'verified' => 2 } } })
    stage_row!
    verdict = described_class.new(pipeline.reload!).call
    expect(verdict).to be_review
    expect(verdict.issues.pluck('code')).to contain_exactly('overwrite_selected', 'partial_duplicates')
    expect(verdict.counts).to include('overwrite_deletions' => 1, 'auto_verified' => 2)
  end

  describe 'overwrite actions counted by what acts with the current modes (0.10.124)' do
    def candidates(corrections:, deletions:)
      Array.new(corrections) { |index| { 'id' => 100 + index, 'action' => 'correct', 'target_state' => 'target_unbound' } } +
        Array.new(deletions) { |index| { 'id' => 200 + index, 'action' => 'delete', 'target_state' => 'target_bound' } } +
        [{ 'id' => 300, 'action' => 'keep', 'target_state' => 'target_missing' }]
    end

    def verdict_for(correction:, purge:, corrections: 2, deletions: 3)
      write_phase5(meta: { 'individual_result_overwrite' => {
                     'correction_enabled' => correction, 'purge_enabled' => purge,
                     'snapshot' => { 'version' => DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION,
                                     'candidates' => candidates(corrections:, deletions:) }
                   } })
      stage_row!
      described_class.new(pipeline.reload!).call
    end

    def issue(verdict, code) = verdict.issues.find { |row| row['code'] == code }

    it 'reviews the corrections and lists the deletions left inert by purge off as an info line', :aggregate_failures do
      verdict = verdict_for(correction: true, purge: false)
      expect(issue(verdict, 'overwrite_selected')).to include('level' => 'review', 'count' => 2)
      expect(issue(verdict, 'overwrite_deletions_inactive')).to include('level' => 'info', 'count' => 3)
      expect(verdict.counts).to include('overwrite_deletions' => 0)
    end

    it 'is clean when the only actions are deletions (default duplicates) inert with purge off' do
      verdict = verdict_for(correction: true, purge: false, corrections: 0)
      expect(verdict).to be_clean
      expect(verdict.issues.pluck('code', 'level')).to eq([%w[overwrite_deletions_inactive info]])
    end

    it 'reviews the corrections and the deletions with purge on (nothing inert)', :aggregate_failures do
      verdict = verdict_for(correction: true, purge: true)
      expect(issue(verdict, 'overwrite_selected')).to include('level' => 'review', 'count' => 5)
      expect(issue(verdict, 'overwrite_deletions_inactive')).to be_nil
      expect(verdict.counts).to include('overwrite_deletions' => 3)
    end

    it 'keeps the corrections marked while correction is off a review item (the source rows would duplicate the old ones)', :aggregate_failures do
      verdict = verdict_for(correction: false, purge: false)
      expect(verdict).to be_review
      expect(issue(verdict, 'overwrite_selected')).to be_nil
      expect(issue(verdict, 'overwrite_correction_inactive')).to include('level' => 'review', 'count' => 2)
      expect(issue(verdict, 'overwrite_deletions_inactive')).to include('level' => 'info', 'count' => 3)
    end
  end

  it 'reads a malformed overwrite block as no selection (the commit preflight blocks it), without failing the verdict' do
    write_phase5(meta: { 'individual_result_overwrite' => { 'correction_enabled' => true, 'snapshot' => { 'version' => 4 } } })
    stage_row!
    verdict = described_class.new(pipeline.reload!).call
    expect(verdict).to be_clean
    expect(verdict.counts).not_to have_key('overwrite_deletions')
    expect(pipeline.verdict(5, refresh: true).status).not_to eq('failed')
  end

  describe 'ranks (_meta.ranks of Import::Phase5Steps::ProgramRanks)' do
    let(:recomputed) do
      { 'program_key' => '1-50SL-M45-F', 'relay' => false, 'rows_count' => 4,
        'rows' => [{ 'name' => 'AA Ada', 'time' => "0'30\"00", 'printed' => 2, 'computed' => 1 },
                   { 'name' => 'BB Bea', 'time' => "0'31\"00", 'printed' => 1, 'computed' => 2 }] }
    end
    let(:unverified) { { 'program_key' => '1-S4X50SL-160-199-F', 'relay' => true, 'missing_count' => 2, 'missing_ids' => [7, 8] } }
    let(:ranks) do
      { 'version' => 1, 'recomputed' => [recomputed], 'recomputed_count' => 1, 'unverified' => [], 'unverified_count' => 0 }
    end

    before(:each) { allow(Import::Phase5Steps::ProgramRanks).to receive(:stale?).and_return(false) }

    def verdict_with(ranks)
      write_phase5(meta: { 'ranks' => ranks })
      stage_row!
      described_class.new(pipeline.reload!).call
    end

    it 'lists the recomputed programs as an info line for a crawler source', :aggregate_failures do
      verdict = verdict_with(ranks)
      expect(verdict).to be_clean
      issue = verdict.issues.find { |row| row['code'] == 'ranks_recomputed' }
      expect(issue).to include('level' => 'info', 'count' => 1)
      expect(issue['details']).to eq(["1-50SL-M45-F: AA Ada 0'30\"00 2 → 1, BB Bea 0'31\"00 1 → 2, +2"])
      expect(verdict.counts).to include('ranks_recomputed' => 1, 'ranks_unverified' => 0)
    end

    it 'lists the kept programs of a FINA/LEN source as an info line, even for a PDF-extracted source', :aggregate_failures do
      allow(pipeline).to receive(:source_json).and_return('_meta' => { 'source' => 'pdf_profile' })
      verdict = verdict_with(ranks.merge('recomputed' => [], 'recomputed_count' => 0, 'kept' => [recomputed], 'kept_count' => 1))
      expect(verdict).to be_clean
      expect(verdict.issues.find { |row| row['code'] == 'ranks_kept' }).to include('level' => 'info', 'count' => 1)
      expect(verdict.counts).to include('ranks_kept' => 1)
    end

    it 'asks a review of the recomputed ranks of a PDF-extracted source (a misread row?)' do
      allow(pipeline).to receive(:source_json).and_return('_meta' => { 'source' => 'pdf_profile' })
      verdict = verdict_with(ranks)
      expect(verdict).to be_review
      expect(verdict.issues.find { |row| row['code'] == 'ranks_recomputed' }).to include('level' => 'review')
    end

    it 'asks a review of the programs whose ranks could not be checked, for every source', :aggregate_failures do
      verdict = verdict_with(ranks.merge('recomputed' => [], 'recomputed_count' => 0, 'unverified' => [unverified], 'unverified_count' => 1))
      expect(verdict).to be_review
      issue = verdict.issues.find { |row| row['code'] == 'ranks_unverified' }
      expect(issue).to include('level' => 'review', 'count' => 1)
      expect(issue['details']).to eq(['relay 1-S4X50SL-160-199-F: 2 valid DB result(s) not in the source (7, 8)'])
      expect(verdict.issues.pluck('code')).not_to include('ranks_recomputed')
    end

    it 'asks a review when the staged ranks are out of date (never blocked)' do
      allow(Import::Phase5Steps::ProgramRanks).to receive(:stale?).and_return(true)
      verdict = verdict_with({})
      expect(verdict).to be_review
      expect(verdict.issues.pluck('code', 'level')).to eq([%w[ranks_stale review]])
    end

    it 'lists the stale ranks once: as the blocking preflight error when the preflight reported them (0.10.124)', :aggregate_failures do
      allow(Import::Phase5Steps::ProgramRanks).to receive(:stale?).and_return(true)
      stale = Import::CommitPreflight::Result.new(errors: [{ code: 'ranks_stale', message: 'rebuild Step 5', count: 1 }], warnings: [])
      allow(Import::CommitPreflight).to receive(:new).and_return(instance_double(Import::CommitPreflight, call: stale))
      verdict = verdict_with({})
      expect(verdict).to be_blocked
      expect(verdict.issues.pluck('code', 'level')).to eq([%w[preflight_ranks_stale blocked]])
      expect(Import::Phase5Steps::ProgramRanks).not_to have_received(:stale?)
    end

    it 'never fails the verdict when the stale check raises' do
      allow(Import::Phase5Steps::ProgramRanks).to receive(:stale?).and_raise(ActiveRecord::StatementInvalid, 'gone')
      expect(verdict_with({})).to be_clean
    end

    it 'reads an older or malformed block as no rank issue', :aggregate_failures do
      expect(verdict_with(ranks.merge('version' => 0))).to be_clean
      write_phase5(meta: { 'ranks' => 'oops' })
      expect(described_class.new(pipeline.reload!).call.issues).to be_empty
    end
  end

  it 'is clean for a result-free source once Phase 1 is valid (result_free_manifest)' do
    FileUtils.cp(Rails.root.join('spec/fixtures/data_fix/pipeline/result_free_manifest.json'), pipeline.source_path)
    [2, 3].each { |phase| FileUtils.rm_f(pipeline.phase_path(phase)) } # (a manifest source needs Phase 1 only)
    pipeline.send(:stamp_built!, 1)
    write_phase5
    stub_valid_structure
    expect(described_class.new(pipeline.reload!).call).to be_clean
    summary = pipeline.summary
    expect(summary.result_free).to be true
    expect([2, 3, 4].map { |phase| summary[phase].status }).to all(eq('clean'))
    expect(summary[2].counts).to include('skipped' => true)
  end
end
