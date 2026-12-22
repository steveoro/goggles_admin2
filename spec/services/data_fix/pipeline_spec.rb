# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::Pipeline do
  let(:tmp_dir) { Dir.mktmpdir('pipeline-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def write_phase(phase, data)
    PhaseFileManager.new(pipeline.phase_path(phase)).write!(data:, meta: { 'generator' => 'spec' })
    pipeline.reload!
  end

  # Phase 4 + flat phase 5 files stamped as built.
  def add_later_phases
    write_phase(4, 'sessions' => [{ 'session_order' => 1, 'events' => [{ 'key' => '50SL', 'session_order' => 1, 'event_type_id' => 1, 'id' => nil }] }])
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!('name' => 'phase5', 'programs' => [])
    pipeline.reload!
    [4, 5].each { |phase| pipeline.send(:stamp_built!, phase) }
    pipeline.reload!
  end

  def stub_recipe
    allow(DataFix::Pipeline::Recipes).to receive(:build) do |pipe, phase|
      PhaseFileManager.new(pipe.phase_path(phase)).write!(data: { 'rebuilt' => phase, 'teams' => [], 'swimmers' => [] }, meta: {})
      { notice: "built #{phase}" }
    end
  end

  describe 'edit markers' do
    it 'treats a stamped, untouched phase as not edited and a hand-edited one as edited' do
      expect(pipeline.edited?(2)).to be false
      data = PhaseFileManager.new(pipeline.phase_path(2)).data
      data['teams'].first['team_id'] = 1
      File.write(pipeline.phase_path(2), JSON.generate('_meta' => pipeline.phase_meta(2), 'data' => data))
      expect(pipeline.reload!.edited?(2)).to be true
    end

    it 'adopts a pre-existing file (no build stamp) as edited, and keeps it adopted on restamp' do
      adopted = pipeline_from_fixture('clean_fin', dir: File.join(tmp_dir, 'b'), stamped: false)
      expect(adopted.edited?(1)).to be true
      expect(adopted.adopted?(1)).to be true
      adopted.restamp!(1)
      expect(adopted.reload!.phase_meta(1).dig('built', 'by')).to eq('adopted')
      expect(adopted.edited?(1)).to be true
    end

    it 'ignores _meta-only writes (retry flag, overwrite metadata)' do
      meta = pipeline.phase_meta(5) if pipeline.phase_exists?(5)
      expect(meta).to be_nil
      payload = JSON.parse(File.read(pipeline.phase_path(1)))
      payload['_meta']['retry_needed'] = true
      File.write(pipeline.phase_path(1), JSON.generate(payload))
      expect(pipeline.reload!.edited?(1)).to be false
    end

    it 'records the operator edit (last actions) in the file and mirrors it in ops' do
      pipeline.summary
      expect(pipeline.mark_edited!(2, action: 'update_phase2_team', user_id: 7)).to be true
      edit = pipeline.reload!.phase_meta(2)['operator_edit']
      expect(edit).to include('user_id' => 7, 'actions' => ['update_phase2_team'])
      expect(pipeline.edited?(2)).to be true
      row = Ops::PhaseVerdict.find_by(pipeline_source: pipeline.source_row, phase: 2)
      expect(row.operator_edited_at).to be_present
      25.times { pipeline.mark_edited!(2, action: 'add_team') }
      expect(pipeline.reload!.phase_meta(2).dig('operator_edit', 'actions').size).to eq(described_class::MAX_EDIT_ACTIONS)
    end

    it 'invalidates the Season board summary on an edit' do
      allow(SeasonBoard::Snapshot).to receive(:invalidate!)
      pipeline.mark_edited!(1, action: 'update_phase1_meeting')
      expect(SeasonBoard::Snapshot).to have_received(:invalidate!).with(242).at_least(:once)
    end
  end

  describe '.downstream_of' do
    it 'lists the phases built on the given ones' do
      expect(described_class.downstream_of([1])).to eq([3, 4, 5])
      expect(described_class.downstream_of([2])).to eq([3, 5])
      expect(described_class.downstream_of([3, 4])).to eq([5])
    end

    it 'is empty for the last phase or none' do
      expect(described_class.downstream_of([5])).to eq([])
      expect(described_class.downstream_of([])).to eq([])
    end
  end

  describe '#rebase_source!' do
    it 'records the current source for a phase, keeping its edits' do
      pipeline.mark_edited!(1, action: 'spec_edit')
      File.write(pipeline.source_path, File.read(pipeline.source_path).sub('Trofeo Fixture Pipeline', 'Trofeo Rinominato'))
      fresh = described_class.for(pipeline.source_path, progress: Import::Progress::Null.new, actor: :auto)
      expect(fresh.stale?(1).pluck('key')).to include('source')

      expect(fresh.rebase_source!(1)).to be(true)
      expect(fresh.reload!.stale?(1)).to eq([])
      expect(fresh.edited?(1)).to be(true)
    end

    it 'does nothing for a missing phase' do
      expect(pipeline.rebase_source!(5)).to be(false)
    end
  end

  describe '#settle!' do
    it 'writes the retry flag and the adopted stamp once, then never again' do
      adopted = pipeline_from_fixture('clean_fin', dir: File.join(tmp_dir, 'c'), stamped: false)
      path = adopted.phase_path(2)
      expect(adopted.settle!(2)).to be false
      expect(adopted.reload!.phase_meta(2)).to include('retry_needed' => false)
      expect(adopted.phase_meta(2).dig('built', 'by')).to eq('adopted')
      mtime = File.mtime(path)
      sleep(0.02)
      adopted.reload!.settle!(2)
      expect(File.mtime(path)).to eq(mtime)
    end
  end

  describe '#stale?' do
    before(:each) { add_later_phases }

    it 'is fresh right after the build' do
      expect((1..5).map { |phase| pipeline.stale?(phase) }).to all(be_empty)
    end

    it 'marks Phase 5 stale after a Phase 4 event edit (and only the phases depending on it)' do
      data = PhaseFileManager.new(pipeline.phase_path(4)).data
      data['sessions'].first['events'].first['event_type_id'] = 2
      write_phase(4, data)

      expect(pipeline.stale?(5)).to contain_exactly(include('upstream' => 4, 'key' => 'p4'))
      expect(pipeline.stale?(3)).to be_empty
      expect(pipeline.verdict(5, refresh: true)).to be_stale
    end

    it 'does not cascade an unrelated upstream edit (team name only)' do
      data = PhaseFileManager.new(pipeline.phase_path(2)).data
      data['teams'].first['editable_name'] = 'Renamed'
      write_phase(2, data)
      expect(pipeline.stale?(3)).to be_empty
      expect(pipeline.stale?(5)).to be_empty
    end

    context 'with team keys printed two ways (F5, 0.20.36: DataFix::TeamAliases)' do
      let(:alpha) { 'ZZ Alpha Fantasia Swim Club' }
      let(:beta) { 'ZZ Beta Fantasia Swim Club' }

      def add_teams!(*teams)
        data = PhaseFileManager.new(pipeline.phase_path(2)).data
        data['teams'] += teams
        write_phase(2, data)
      end

      # (as a build stamps it: every input of the phase, the team groups included)
      def stamp_as_built!(phase)
        pipeline.restamp!(phase, keys: DataFix::Pipeline::Digests::INPUT_KEYS_BY_PHASE.fetch(phase))
      end

      def answer_same!
        data = PhaseFileManager.new(pipeline.phase_path(2)).data
        data['teams'].last['alias_of'] = alpha
        write_phase(2, data)
      end

      it 'marks Phases 3 and 5 stale when two team keys become one team' do
        add_teams!({ 'key' => alpha, 'team_id' => nil }, { 'key' => beta, 'team_id' => nil })
        [3, 5].each { |phase| stamp_as_built!(phase) }
        expect(pipeline.reload!.stale?(3)).to be_empty

        answer_same!
        expect(pipeline.stale?(3)).to contain_exactly(include('key' => 'p2_aliases'))
        expect(pipeline.stale?(5)).to contain_exactly(include('key' => 'p2_aliases'))
      end

      # (review of 0.20.36) a later Step 2 save or runner write never re-stamps the team groups: stale until a rebuild
      it 'keeps them stale after a cascade or runner re-stamp' do
        add_teams!({ 'key' => alpha, 'team_id' => nil }, { 'key' => beta, 'team_id' => nil })
        [3, 5].each { |phase| stamp_as_built!(phase) }
        answer_same!
        pipeline.restamp!(3) # (a runner write: refresh of the new swimmers)
        pipeline.restamp!(5, keys: ['p2'])

        expect(pipeline.reload!.stale?(3)).to contain_exactly(include('key' => 'p2_aliases'))
        expect(pipeline.stale?(5)).to contain_exactly(include('key' => 'p2_aliases'))
      end

      # A phase built before 0.20.36 has no 'p2_aliases' input: stale only when a group holds a new key (two keys of
      # one bound team commit right as they are, 0.20.12)
      it 'judges a phase built before 0.20.36 by its groups with a new key' do
        add_teams!({ 'key' => alpha, 'team_id' => 3 }, { 'key' => "#{alpha} Roma", 'team_id' => 3 })
        [3, 5].each do |phase|
          stamp_as_built!(phase)
          payload = JSON.parse(File.read(pipeline.phase_path(phase)))
          payload['_meta']['built']['inputs'].delete('p2_aliases')
          File.write(pipeline.phase_path(phase), JSON.generate(payload))
        end
        expect(pipeline.reload!.stale?(3)).to be_empty

        add_teams!({ 'key' => beta, 'team_id' => nil }, { 'key' => "#{beta} Roma", 'team_id' => nil, 'alias_of' => beta })
        expect(pipeline.stale?(3).pluck('key')).to contain_exactly('p2', 'p2_aliases')
      end
    end

    it 'flags the new entities when the local DB was committed to since the build' do
      described_class.bump_db_generation!
      expect(pipeline.reload!.stale?(2)).to include(include('key' => 'db'))
      expect(pipeline.stale?(1)).to be_empty
    end

    # A Step 3 save carries the swimmer's ids, key and badge into the staged rows (DataFix::SwimmerCascade), then
    # restamps the 'p3' input of Phase 5. A gender or a category decides the program of the swimmer's results instead:
    # only a rebuild of Phase 5 moves them, so that change must leave Phase 5 stale ('p3_programs').
    context 'with a Step 3 swimmer save followed by the swimmer cascade restamp' do
      let(:programs_reason) do
        { 'upstream' => 3, 'what' => 'swimmer genders and categories', 'key' => 'p3_programs' }
      end

      def save_swimmer!(**changes)
        data = PhaseFileManager.new(pipeline.phase_path(3)).data
        data['swimmers'].first.merge!(changes.stringify_keys)
        write_phase(3, data)
        pipeline.restamp!(5, keys: ['p3'])
        pipeline.reload!
      end

      it 'marks Phase 5 stale when the swimmer gets a gender' do
        save_swimmer!(gender_type_code: 'F')
        expect(pipeline.stale?(5)).to eq([programs_reason])
        expect(pipeline.verdict(5, refresh: true)).to be_stale
      end

      it 'marks Phase 5 stale when the swimmer gets another category' do
        save_swimmer!(category_type_id: 1235, category_type_code: 'M50')
        expect(pipeline.stale?(5)).to eq([programs_reason])
      end

      it 'keeps Phase 5 fresh when only the ids changed' do
        save_swimmer!(swimmer_id: 800_999)
        expect(pipeline.stale?(5)).to be_empty
      end

      it 'does not judge a Phase 5 built before the input existed' do
        payload = JSON.parse(File.read(pipeline.phase_path(5)))
        payload['_meta']['built']['inputs'].delete('p3_programs')
        File.write(pipeline.phase_path(5), JSON.generate(payload))
        pipeline.reload!

        save_swimmer!(gender_type_code: 'F')
        expect(pipeline.stale?(5)).to be_empty
      end
    end

    context 'with individual results staged by older binding rules (staging_rules)' do
      let(:staging_reason) { { 'upstream' => 5, 'what' => 'staging_rules', 'key' => 'populator' } }

      def stamp_populate!(populate)
        payload = JSON.parse(File.read(pipeline.phase_path(5)))
        payload['_meta']['populate'] = populate
        File.write(pipeline.phase_path(5), JSON.generate(payload))
        pipeline.reload!
      end

      before(:each) do
        GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'pipeline-staging-rules', phase_file_path: pipeline.source_path,
                                                             rank: 1)
      end

      it 'marks Phase 5 stale when the populate stats carry no binding version or an older one' do
        expect(pipeline.stale?(5)).to eq([staging_reason])
        stamp_populate!('mir_created' => 1, 'binding_version' => 1)
        expect(pipeline.stale?(5)).to eq([staging_reason])
        expect(pipeline.verdict(5, refresh: true)).to be_stale
        expect(pipeline.verdict(5).stale_reasons.pluck('what')).to eq(['staging_rules'])
      end

      it 'is fresh with the current binding version' do
        stamp_populate!('mir_created' => 1, 'binding_version' => Import::Phase5Populator::BINDING_VERSION)
        expect(pipeline.stale?(5)).to be_empty
      end

      it 'is fresh when no individual result is staged for the source' do
        GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: pipeline.source_path).delete_all
        expect(pipeline.stale?(5)).to be_empty
      end

      it 'never applies to the other phases' do
        expect((1..4).map { |phase| pipeline.stale?(phase) }).to all(be_empty)
      end

      it 'lets a prepare rebuild an unedited Phase 5, and stops at an edited one (stale, holds edits)' do
        stub_recipe
        pipeline.prepare!(up_to: 5)
        expect(DataFix::Pipeline::Recipes).to have_received(:build).once.with(pipeline, 5)

        add_later_phases
        pipeline.mark_edited!(5, action: 'update_individual_result_overwrite')
        pipeline.reload!.prepare!(up_to: 5)
        expect(DataFix::Pipeline::Recipes).to have_received(:build).once
        expect(pipeline.verdict(5).issues.pluck('code')).to include('edited_stale')
      end
    end
  end

  describe 'VERDICT_VERSION' do
    it 'is 12 (3: the Phase 5 ranks, the overwrite actions counted by mode and the new preflight errors; 4: the relay overwrite block; ' \
       '5: swimmer ids shared by two swimmers, swimmers staged twice in a program; 6: one swimmer under two spellings of a team; ' \
       '7: new swimmers that may be one, a new key that is a bound one cut short; 8: a team printed two ways; ' \
       '9: new swimmers paired on the years of their cards, two new team keys equal once normalised; ' \
       '10: the ranks of a FINA/LEN source kept as printed; 11: a new key marked the same swimmer only when the years on the cards agree; ' \
       '12: the relays left out of the staging are a review, confirmed on the commit summary)' do
      expect(described_class::VERDICT_VERSION).to eq(12)
    end

    # (SeasonBoard::PipelineIndex judges the stored verdicts of a source nobody opens by it)
    it 'is recorded on every stored verdict row, failed verdicts included (counts _verdict_version)' do
      pipeline.summary
      rows = Ops::PhaseVerdict.where(pipeline_source: pipeline.source_row)
      expect(rows.size).to eq(5)
      expect(rows.map { |row| row.counts['_verdict_version'] }).to all(eq(described_class::VERDICT_VERSION))

      pipeline.send(:store_failed_verdict, 1, StandardError.new('solver exploded'))
      expect(rows.find_by(phase: 1).counts).to include('_verdict_version' => described_class::VERDICT_VERSION, '_message' => include('solver exploded'))
    end
  end

  describe '#build_phase!' do
    it 'refuses an edited phase without force (EditedPhaseError) and rebuilds it with force' do
      stub_recipe
      pipeline.mark_edited!(2, action: 'add_team')
      expect { pipeline.build_phase!(2) }.to raise_error(described_class::EditedPhaseError)
      verdict = pipeline.build_phase!(2, force: true)
      expect(verdict).to be_a(DataFix::Verdict)
      meta = pipeline.reload!.phase_meta(2)
      expect(meta['operator_edit']).to be_nil
      expect(meta['built']).to include('by' => 'auto', 'inputs' => include('source', 'season'))
      expect(pipeline.edited?(2)).to be false
    end

    it 'raises MissingUpstreamError when an upstream phase file is missing (unless lenient)' do
      stub_recipe
      FileUtils.rm_f(pipeline.phase_path(2))
      expect { pipeline.reload!.build_phase!(3) }.to raise_error(described_class::MissingUpstreamError, /phase 2/)
      expect { pipeline.build_phase!(3, strict_upstream: false) }.not_to raise_error
    end

    it 'raises LeaseBusyError while another owner builds the source' do
      stub_recipe
      pipeline.source_row.acquire_lease!('job:other')
      expect { pipeline.build_phase!(1, force: true) }.to raise_error(described_class::LeaseBusyError)
      pipeline.source_row.release_lease!('job:other')
      expect { pipeline.build_phase!(1, force: true) }.not_to raise_error
      expect(pipeline.source_row.reload.lease_owner).to be_nil
    end

    it 'stores a failed verdict (with the message) when the recipe raises' do
      allow(DataFix::Pipeline::Recipes).to receive(:build).and_raise(StandardError, 'solver exploded')
      expect { pipeline.build_phase!(1, force: true) }.to raise_error(StandardError, 'solver exploded')
      row = Ops::PhaseVerdict.find_by(pipeline_source: pipeline.source_row, phase: 1)
      expect(row.status).to eq('failed')
      expect(row.counts['_message']).to include('solver exploded')
    end

    it 'builds a real Phase 2 without any ImportStatusChannel broadcast for a job (Null progress)' do
      File.write(pipeline.source_path, JSON.generate('layoutType' => 4, 'teams' => { 'Squadra Fixture Zq' => 'Squadra Fixture Zq' }))
      allow(ActionCable.server).to receive(:broadcast)
      pipeline.reload!.build_phase!(2, force: true)
      expect(ActionCable.server).not_to have_received(:broadcast)
      expect(pipeline.phase_data(2)['teams'].pluck('key')).to eq(['Squadra Fixture Zq'])
    end
  end

  describe 'Phase 5 build: the individual-result overwrite block (0.10.109)' do
    let(:reconciler) { DataFix::IndividualResultOverwriteReconciler }

    def discovered(id, target_state)
      row = { 'id' => id, 'meeting_program_id' => 200 + id, 'swimmer_id' => 1, 'team_id' => 2, 'minutes' => 0, 'seconds' => 36,
              'hundredths' => 5, 'target_state' => target_state, 'merge_target_import_key' => "import-#{id}", 'merge' => false,
              'review_required' => false, 'review_reasons' => [] }
      row.merge('action' => reconciler.default_action_for(row))
    end

    def overwrite_meta(source = pipeline)
      source.reload!.phase_meta(5)['individual_result_overwrite']
    end

    before(:each) do
      add_later_phases
      # (the populator rewrites the program list and keeps the '_meta' of the file, as Import::Phase5Populator does)
      populator = instance_double(Import::Phase5Populator)
      allow(Import::Phase5Populator).to receive(:new) do |source_path:, **|
        allow(populator).to receive(:populate!) do
          path = source_path.sub('.json', '-phase5.json')
          meta = File.exist?(path) ? JSON.parse(File.read(path))['_meta'] : nil
          PhaseFileManager.new(path).write_payload!({ '_meta' => meta, 'name' => 'phase5', 'programs' => [{ 'event_code' => '50SL' }] }.compact)
          { mir_created: 1, laps_created: 0, errors: [], binding_version: Import::Phase5Populator::BINDING_VERSION, cross_team_bindings: 1,
            ambiguous_bindings: [{ meeting_program_id: 7, swimmer_id: 8, import_keys: %w[k1 k2], mir_ids: [9] }], ambiguous_bindings_count: 1 }
        end
        populator
      end
      allow(DataFix::ResultVerifier).to receive(:new).and_return(instance_double(DataFix::ResultVerifier, verify_all!: { 'verified' => 0 }))
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'pipeline-overwrite-mir', phase_file_path: pipeline.source_path)
    end

    it 'builds the block from the discovery (defaults) without counting as an edit or making the phase stale' do
      allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: [discovered(1, 'target_unbound')]))

      pipeline.build_phase!(5, force: true)

      expect(reconciler).to have_received(:new).with(meeting_id: 19_001, import_rows: [an_object_having_attributes(import_key: 'pipeline-overwrite-mir')])
                                               .at_least(:once) # (the build; the commit preflight of the verdict again)
      expect(overwrite_meta).to include('correction_enabled' => true, 'purge_enabled' => false)
      expect(overwrite_meta['snapshot']['candidates'].pluck('id', 'action')).to eq([[1, 'correct']])
      expect(pipeline.phase_meta(5)['built']).to include('by' => 'auto')
      expect(pipeline.edited?(5)).to be false
      expect(pipeline.stale?(5)).to be_empty
    end

    it 'keeps the binding stats of the populate in _meta.populate' do
      allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: []))

      pipeline.build_phase!(5, force: true)

      expect(pipeline.reload!.phase_meta(5)['populate']).to include(
        'binding_version' => Import::Phase5Populator::BINDING_VERSION, 'cross_team_bindings' => 1, 'ambiguous_bindings_count' => 1,
        'ambiguous_bindings' => [{ 'meeting_program_id' => 7, 'swimmer_id' => 8, 'import_keys' => %w[k1 k2], 'mir_ids' => [9] }]
      )
    end

    it 'keeps the relay category tally of the populate in _meta.populate (read by the verdict and the preflight)' do
      relay = { 'program_key' => '1-S4X50SL-?-M', 'team' => 'NUOTO BETA', 'relay_name' => nil, 'timing' => "1'59.00", 'printed' => nil,
                'age_sum' => nil, 'computed' => nil, 'reason' => 'category' }
      tally = { printed: 3, computed: 1, undivided: 0, unresolved: 1, inconsistent: 0, gender_unresolved: 0, not_staged: 1,
                inconsistent_relays: [], unresolved_relays: [relay.symbolize_keys] }

      summary = pipeline.send(:populate_summary, { relay_categories: tally })

      expect(summary['relay_categories']).to include('not_staged' => 1, 'unresolved' => 1, 'printed' => 3, 'unresolved_relays' => [relay])
      expect(pipeline.send(:populate_summary, {})['relay_categories']).to eq({})
    end

    it 'keeps the two counts of the rank step in _meta.populate (the lists stay in _meta.ranks)' do
      allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: []))
      allow(Import::Phase5Steps::ProgramRanks).to receive(:refresh!)
        .and_return(ranks_recomputed: [{ 'program_key' => 'p' }], ranks_recomputed_count: 2, ranks_unverified: [], ranks_unverified_count: 1)

      pipeline.build_phase!(5, force: true)

      populate = pipeline.reload!.phase_meta(5)['populate']
      expect(populate).to include('ranks_recomputed_count' => 2, 'ranks_unverified_count' => 1)
      expect(populate.keys).not_to include('ranks_recomputed', 'ranks_unverified')
    end

    it 'refreshes the block at every rebuild: switches and operator choices kept, new candidates added, gone ones dropped' do
      allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: [discovered(1, 'target_unbound'), discovered(2, 'target_missing')]))
      pipeline.build_phase!(5, force: true)
      block = overwrite_meta
      block['purge_enabled'] = true
      block['snapshot']['candidates'].each { |row| row['action'] = row['id'] == 1 ? 'keep' : 'delete' }
      DataFix::OverwriteMetadata.store_overwrite!(pipeline.phase_path(5), block)

      allow(reconciler).to receive(:new).and_return(instance_double(reconciler, discover: [discovered(1, 'target_unbound'), discovered(3, 'target_unbound')]))
      pipeline.reload!.build_phase!(5, force: true)

      expect(overwrite_meta).to include('correction_enabled' => true, 'purge_enabled' => true)
      expect(overwrite_meta['snapshot']['candidates'].pluck('id', 'action')).to eq([[1, 'keep'], [3, 'correct']])
    end

    it 'leaves the Phase 5 file of a result-free source without any overwrite block' do
      GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: pipeline.source_path).delete_all
      File.write(pipeline.source_path, JSON.generate('layoutType' => 4, 'events' => []))
      allow(reconciler).to receive(:new)
      manifest = described_class.for(pipeline.source_path, progress: Import::Progress::Null.new, actor: :auto)

      manifest.build_phase!(5, force: true)

      expect(reconciler).not_to have_received(:new)
      expect(manifest.reload!.phase_meta(5)).not_to have_key('individual_result_overwrite')
    end
  end

  describe '#prepare!' do
    before(:each) { stub_recipe }

    it 'builds the missing phases in order and skips the fresh ones' do
      FileUtils.rm_f(pipeline.phase_path(3))
      pipeline.reload!.prepare!(up_to: 3)
      expect(DataFix::Pipeline::Recipes).to have_received(:build).once.with(pipeline, 3)
    end

    it 'rebuilds a stale unedited phase but stops at a stale edited one (recorded as stale, reason edited)' do
      data = PhaseFileManager.new(pipeline.phase_path(1)).data
      data['header_date'] = '2025-03-09'
      write_phase(1, data)
      pipeline.send(:stamp_built!, 1)
      pipeline.reload!.mark_edited!(3, action: 'update_phase3_swimmer')

      pipeline.reload!.prepare!(up_to: 3)

      expect(DataFix::Pipeline::Recipes).not_to have_received(:build)
      verdict = pipeline.verdict(3)
      expect(verdict).to be_stale
      expect(verdict.issues.pluck('code')).to include('edited_stale')
      expect(pipeline.last_prepare_stop).to eq(:edited)
    end

    it 'stops before a phase when +stop_if+ answers a reason, or when the deadline has passed (phase 10)' do
      FileUtils.rm_f(pipeline.phase_path(3))
      pipeline.reload!.prepare!(up_to: 3, stop_if: ->(phase) { :yielded if phase == 3 })
      expect(pipeline.last_prepare_stop).to eq(:yielded)
      expect(DataFix::Pipeline::Recipes).not_to have_received(:build)

      pipeline.reload!.prepare!(up_to: 3, deadline: 1.second.ago)
      expect(pipeline.last_prepare_stop).to eq(:deadline)
      pipeline.reload!.prepare!(up_to: 3)
      expect(pipeline.last_prepare_stop).to be_nil
    end
  end

  describe '#hold_lease! (phase 10: a prepare job keeps the lease for its whole run)' do
    it 'keeps the lease across the builds made inside and releases it at the end' do
      stub_recipe
      job_pipeline = described_class.for(pipeline.source_path, progress: Import::Progress::Null.new, actor: :auto, lease_owner: 'job:42')
      owners = []
      job_pipeline.hold_lease!(ttl: 25.minutes) do
        job_pipeline.build_phase!(1)
        owners << job_pipeline.source_row.reload.lease_owner
        job_pipeline.build_phase!(2)
        owners << job_pipeline.source_row.reload.lease_owner
      end
      expect(owners).to eq(%w[job:42 job:42])
      expect(job_pipeline.source_row.reload.lease_owner).to be_nil
    end

    it 'raises LeaseBusyError while someone else holds it' do
      pipeline.source_row.acquire_lease!('operator:1:x')
      job_pipeline = described_class.for(pipeline.source_path, progress: Import::Progress::Null.new, actor: :auto, lease_owner: 'job:42')
      expect { job_pipeline.hold_lease! { nil } }.to raise_error(described_class::LeaseBusyError)
    end
  end

  describe '#any_edited?' do
    it 'is true for adopted pre-existing files and for an operator edit, false for stamped files' do
      expect(pipeline.any_edited?).to be false
      expect(pipeline_from_fixture('clean_fin', dir: File.join(tmp_dir, 'adopted'), stamped: false).any_edited?).to be true
      pipeline.mark_edited!(1, action: 'update_phase1_meeting')
      expect(pipeline.reload!.any_edited?).to be true
    end
  end

  describe '#invalidate!' do
    before(:each) { add_later_phases }

    it 'deletes the unedited target phases after .orig backups, with their staging rows' do
      GogglesDb::DataImportMeetingIndividualResult.create!(import_key: 'pipeline-spec-mir', phase_file_path: pipeline.source_path)
      result = pipeline.invalidate!(phases: [3, 4, 5], reason: :categories_normalized)

      expect(result).to include(refused: false, deleted_temp_rows: 1)
      [3, 4, 5].each { |phase| expect(File).not_to exist(pipeline.phase_path(phase)) }
      expect(result[:backups].size).to eq(3)
      result[:backups].each { |backup| expect(File).to exist(backup) }
      expect(File).to exist(pipeline.phase_path(2))
    end

    it 'deletes nothing when a target phase is edited, and marks the source blocked' do
      pipeline.mark_edited!(4, action: 'update_phase4_event')
      result = pipeline.reload!.invalidate!(phases: [3, 4, 5], reason: :categories_normalized)

      expect(result).to include(refused: true, kept: [4])
      [3, 4, 5].each { |phase| expect(File).to exist(pipeline.phase_path(phase)) }
      expect(pipeline.source_row.reload).to have_attributes(stage: 'blocked', stage_reason: 'source_changed_under_edits')
      expect(pipeline.summary).to have_attributes(stage: 'blocked', source_changed: true)
    end

    it 'deletes nothing, even forced, while another build holds the lease (phase 10: a prepare job)' do
      pipeline.source_row.acquire_lease!('job:42')
      result = described_class.for(pipeline.source_path, progress: Import::Progress::Null.new)
                              .invalidate!(phases: [3, 4, 5], reason: :operator_discard, force: true)
      expect(result).to include(refused: true, leased: true)
      [3, 4, 5].each { |phase| expect(File).to exist(pipeline.phase_path(phase)) }
      expect(pipeline.source_row.reload.stage).not_to eq('blocked')
    end

    it 'deletes the edited phases too when forced (operator discard), clearing the block' do
      pipeline.mark_edited!(4, action: 'update_phase4_event')
      pipeline.reload!.invalidate!(phases: [3, 4, 5], reason: :categories_normalized)
      pipeline.reload!.invalidate!(phases: [3, 4, 5], reason: :operator_discard, force: true)
      [3, 4, 5].each { |phase| expect(File).not_to exist(pipeline.phase_path(phase)) }
      expect(pipeline.source_row.reload.source_changed_under_edits?).to be false
    end
  end

  describe '#summary' do
    it 'stores the stage and the verdicts, reusing the cached rows while the files do not change' do
      stub_valid_structure
      pipeline.relay_enrichment_count = 0
      summary = pipeline.summary
      expect(summary.stage).to eq('needs_review') # (phases 4 and 5 not built yet)
      expect(summary.review_phase).to eq(4)
      expect(pipeline.source_row.reload.stage).to eq('needs_review')
      expect(Ops::PhaseVerdict.where(pipeline_source: pipeline.source_row).count).to eq(5)

      allow(DataFix::Verdicts::Phase2).to receive(:new).and_call_original
      described_class.for(pipeline.source_path, progress: Import::Progress::Null.new).summary
      expect(DataFix::Verdicts::Phase2).not_to have_received(:new)
    end
  end

  describe '#refresh_new_entities!: the fields of a re-resolved new swimmer (0.10.124)' do
    let(:solver) { instance_double(Import::Solvers::SwimmerSolver, prepare_context!: nil) }
    let(:cut_key) { '|ROSSIQZ|MARIA|1980|ZZ Team' }
    let(:guessed_key) { '|VERDIQZ|ANNA|1982|ZZ Team' }
    let(:flagged_key) { 'M|BIANCHIQZ|LUCA|1975|ZZ Team' }
    let(:fresh_by_key) do
      {
        # (bound through the meeting roster: DB name and gender adopted, name cut by the source)
        cut_key => { 'key' => "F#{cut_key}", 'swimmer_id' => 700_001, 'complete_name' => 'ROSSIQZ MARIA GRAZIA', 'last_name' => 'ROSSIQZ',
                     'first_name' => 'MARIA GRAZIA', 'match_kind' => 'meeting_roster', 'roster_net' => 'meeting', 'name_cut_in_source' => true,
                     'source_name' => 'ROSSIQZ MARIA', 'match_percentage' => 100.0, 'fuzzy_matches' => [{ 'id' => 700_001 }],
                     'gender_guessed' => false, 'similar_on_team' => false, 'gender_type_code' => 'F', 'category_type_id' => 501,
                     'category_type_code' => 'M45' },
        # (a high-confidence fuzzy match giving the gender)
        guessed_key => { 'key' => "F#{guessed_key}", 'swimmer_id' => 700_002, 'complete_name' => 'VERDIQZ ANNA', 'last_name' => 'VERDIQZ',
                         'first_name' => 'ANNA', 'gender_guessed' => true, 'similar_on_team' => false, 'match_percentage' => 89.9,
                         'fuzzy_matches' => [{ 'id' => 700_002 }], 'gender_type_code' => 'F', 'category_type_id' => 501, 'category_type_code' => 'M40' },
        # (a stored gender: never replaced; the flags of the earlier resolution dropped)
        flagged_key => { 'key' => flagged_key, 'swimmer_id' => nil, 'complete_name' => 'BIANCHIQZ LUCA', 'gender_guessed' => false,
                         'similar_on_team' => false, 'match_percentage' => 40.0, 'fuzzy_matches' => [], 'gender_type_code' => 'F',
                         'category_type_id' => 999, 'category_type_code' => 'X99' }
      }
    end

    def stored_swimmers
      pipeline.reload!.phase_data(3)['swimmers'].index_by { |row| row['key'] }
    end

    before(:each) do
      swimmers = [
        { 'key' => cut_key, 'last_name' => 'ROSSIQZ', 'first_name' => 'MARIA', 'complete_name' => 'ROSSIQZ MARIA', 'year_of_birth' => 1980,
          'gender_type_code' => nil, 'swimmer_id' => nil, 'category_type_id' => nil },
        { 'key' => guessed_key, 'last_name' => 'VERDIQZ', 'first_name' => 'ANNA', 'complete_name' => 'VERDIQZ ANNA', 'year_of_birth' => 1982,
          'gender_type_code' => '', 'swimmer_id' => nil },
        { 'key' => flagged_key, 'last_name' => 'BIANCHIQZ', 'first_name' => 'LUCA', 'complete_name' => 'BIANCHIQZ LUCA', 'year_of_birth' => 1975,
          'gender_type_code' => 'M', 'category_type_id' => 11, 'category_type_code' => 'M50', 'swimmer_id' => nil,
          'roster_conflict' => 'several', 'roster_net' => 'team', 'team_cross_ref' => { 'has_similar' => true }, 'similar_on_team' => true,
          'auto_assigned_from_secondary_match' => true }
      ]
      write_phase(3, pipeline.phase_data(3).merge('swimmers' => swimmers, 'badges' => []))
      allow(Import::Solvers::SwimmerSolver).to receive(:new).and_return(solver)
      allow(solver).to receive(:re_resolve_entry) { |entry| fresh_by_key[entry['key']] }
    end

    it 'keeps the roster binding flags and adopts the gender and category for an entry stored without a gender', :aggregate_failures do
      expect(pipeline.refresh_new_entities![:swimmers]).to eq(2)

      swimmer = stored_swimmers.fetch(cut_key) # (the key stays the stored one: badges and staged rows refer to it)
      expect(swimmer).to include('swimmer_id' => 700_001, 'complete_name' => 'ROSSIQZ MARIA GRAZIA', 'match_kind' => 'meeting_roster',
                                 'roster_net' => 'meeting', 'name_cut_in_source' => true, 'source_name' => 'ROSSIQZ MARIA',
                                 'gender_type_code' => 'F', 'category_type_id' => 501, 'category_type_code' => 'M45')
      expect(stored_swimmers.fetch(guessed_key)).to include('swimmer_id' => 700_002, 'gender_guessed' => true, 'gender_type_code' => 'F',
                                                            'category_type_id' => 501, 'category_type_code' => 'M40')
    end

    it 'never replaces a stored gender and drops the flags the new resolution no longer returns', :aggregate_failures do
      pipeline.refresh_new_entities!

      swimmer = stored_swimmers.fetch(flagged_key)
      expect(swimmer).to include('gender_type_code' => 'M', 'category_type_id' => 11, 'category_type_code' => 'M50', 'similar_on_team' => false,
                                 'gender_guessed' => false)
      expect(swimmer.keys).not_to include('roster_conflict', 'roster_net', 'team_cross_ref', 'auto_assigned_from_secondary_match')
    end
  end

  # Meeting 20158: the twin released by the solver (DataFix::SharedSwimmerIds) must not get his brother's id back
  # when the new swimmers are re-resolved after another commit.
  describe '#refresh_new_entities!: an id already held by another swimmer of the source (0.20.6)' do
    let(:solver) { instance_double(Import::Solvers::SwimmerSolver, prepare_context!: nil) }
    let(:andrea_key) { 'M|DODAROQZ|ANDREA|2002|ZZ Team' }
    let(:matteo_key) { 'M|DODAROQZ|MATTEO|2002|ZZ Team' }
    let(:andrea_match) { { 'swimmer_id' => 700_010, 'complete_name' => 'DODAROQZ ANDREA', 'last_name' => 'DODAROQZ', 'first_name' => 'ANDREA' } }
    let(:fresh) { andrea_match.merge('match_percentage' => 82.6, 'fuzzy_matches' => [{ 'id' => 700_010 }]) }

    def stored_swimmers
      pipeline.reload!.phase_data(3)['swimmers'].index_by { |row| row['key'] }
    end

    def store_swimmers!(*rows)
      write_phase(3, pipeline.phase_data(3).merge('swimmers' => rows, 'badges' => []))
    end

    before(:each) do
      allow(Import::Solvers::SwimmerSolver).to receive(:new).and_return(solver)
      allow(solver).to receive(:re_resolve_entry).and_return(fresh)
    end

    it 'leaves the swimmer unbound, with its printed name and the key holding the id', :aggregate_failures do
      store_swimmers!(andrea_match.merge('key' => andrea_key, 'year_of_birth' => 2002, 'gender_type_code' => 'M'),
                      { 'key' => matteo_key, 'last_name' => 'DODAROQZ', 'first_name' => 'MATTEO', 'complete_name' => 'DODAROQZ MATTEO',
                        'year_of_birth' => 2002, 'gender_type_code' => 'M', 'swimmer_id' => nil })

      expect(pipeline.refresh_new_entities![:swimmers]).to eq(0)
      expect(stored_swimmers.fetch(matteo_key)).to include('swimmer_id' => nil, 'complete_name' => 'DODAROQZ MATTEO', 'first_name' => 'MATTEO',
                                                           'shared_id_released' => andrea_key, 'match_percentage' => 82.6)
    end

    it 'binds the swimmer when the id is held by another key of the same swimmer' do
      store_swimmers!(andrea_match.merge('key' => andrea_key, 'year_of_birth' => 2002, 'gender_type_code' => 'M'),
                      { 'key' => '|DODAROQZ|ANDREA|2002|ZZ Team', 'last_name' => 'DODAROQZ', 'first_name' => 'ANDREA',
                        'complete_name' => 'DODAROQZ ANDREA', 'year_of_birth' => 2002, 'swimmer_id' => nil })

      expect(pipeline.refresh_new_entities![:swimmers]).to eq(1)
      expect(stored_swimmers.fetch('|DODAROQZ|ANDREA|2002|ZZ Team')['swimmer_id']).to eq(700_010)
    end
  end

  describe '#refresh_new_entities!' do
    it 're-resolves only the nil-id rows (confirmed rows and ids left alone) and re-stamps the files' do
      team = FactoryBot.create(:team, name: 'Fixture Team 009', editable_name: 'Fixture Team 009')
      pipeline # (built before the commit below)
      described_class.bump_db_generation!
      expect(pipeline.reload!.stale?(2)).to include(include('key' => 'db'))

      result = pipeline.refresh_new_entities!

      expect(pipeline.reload!.stale?(2)).to be_empty
      teams = pipeline.reload!.phase_data(2)['teams'].index_by { |row| row['key'] }
      expect(teams['Fixture Team 009']['team_id']).to eq(team.id)
      expect(teams['Fixture Team 001']['team_id']).to eq(900_001)
      expect(result[:teams]).to be >= 1
      expect(pipeline.edited?(2)).to be false
    end
  end
end
