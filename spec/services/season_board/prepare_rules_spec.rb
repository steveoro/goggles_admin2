# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

RSpec.describe SeasonBoard::PrepareRules do
  include SeasonBoardDiskFixtures

  let(:data_dir) { Dir.mktmpdir('prepare-rules') }
  let(:fin_id) { '150091' }

  after(:each) { FileUtils.rm_rf(data_dir) }

  # Pipeline facts of one source (SeasonBoard::PipelineIndex::Facts): a clean needs-review at step 2 unless overridden.
  def facts(**overrides)
    SeasonBoard::PipelineIndex::Facts.new(
      source_id: nil, base: 'm', source_path: '/tmp/results.new/232/m-lt4.json', stage: 'needs_review', stage_reason: nil, review_phase: 2,
      review_count: 1, new_teams: 0, new_swimmers: 0, held: false, preparing: false, verdict_count: 5, fresh: true, edited_recorded: false,
      stale_phases: [], db_behind: false, collision_bases: [], last_run: nil, failed: false, source_changed: false, failed_phase: nil,
      failed_message: nil, highest_phase: 3, **overrides
    )
  end

  def run(status: 'done', at: 1.hour.ago)
    FactoryBot.build(:ops_pipeline_run, kind: 'prepare', status:, finished_at: at, updated_at: at, created_at: at)
  end

  describe '.review_request' do
    it 'asks a refresh of the new entities when the DB moved since the build' do
      expect(described_class.review_request(facts(db_behind: true))).to eq(described_class::Request.new(mode: 'refresh_new_entities', up_to: 5, phases: nil))
    end

    it 'asks a rebuild of the stale phases, or of the whole source when its verdicts are not fresh' do
      expected = described_class::Request.new(mode: 'rebuild_stale', up_to: 5, phases: nil)
      expect(described_class.review_request(facts(stale_phases: [2]))).to eq(expected)
      expect(described_class.review_request(facts(fresh: false))).to eq(expected)
    end

    it 'asks the Phase 5 again when the source of its collision was committed after its verdict' do
      source = FactoryBot.create(:ops_pipeline_source, season_id: 232)
      FactoryBot.create(:ops_phase_verdict, pipeline_source: source, phase: 5, checked_at: 1.hour.ago)
      FactoryBot.create(:ops_commit_report, source_base: 'other', status: 'committed', finished_at: 10.minutes.ago)
      request = described_class.review_request(facts(source_id: source.id, collision_bases: ['other']))
      expect(request).to eq(described_class::Request.new(mode: 'rebuild_stale', up_to: 5, phases: [5]))
    end

    it 'asks nothing while the other source of the collision is not committed, nor for a fresh clean source' do
      source = FactoryBot.create(:ops_pipeline_source, season_id: 232)
      FactoryBot.create(:ops_phase_verdict, pipeline_source: source, phase: 5, checked_at: 1.hour.ago)
      expect(described_class.review_request(facts(source_id: source.id, collision_bases: ['other']))).to be_nil
      expect(described_class.review_request(facts)).to be_nil
      expect(described_class.review_request(nil)).to be_nil
    end
  end

  describe '.recently_run?' do
    it 'is true inside the requeue window of a finished run, and of a refused one' do
      expect(described_class.recently_run?(facts(last_run: run(at: 5.minutes.ago)))).to be(true)
      expect(described_class.recently_run?(facts(last_run: run(status: 'refused', at: 30.minutes.ago)))).to be(true)
    end

    it 'is false outside the windows, and without a run' do
      expect(described_class.recently_run?(facts(last_run: run(at: 11.minutes.ago)))).to be(false)
      expect(described_class.recently_run?(facts(last_run: run(status: 'refused', at: 61.minutes.ago)))).to be(false)
      expect(described_class.recently_run?(facts)).to be(false)
    end
  end

  describe '.edited?' do
    let(:entry) { instance_double(SeasonBoard::DiskIndex::Entry) }

    it 'is true for an edited phase file, false for the same files unedited (read from the files themselves)' do
      source = write_json('results.new', 'm-lt4.json', lt4_hash(fin_id:, results: true))
      pipe = DataFix::Pipeline.for(source, progress: Import::Progress::Null.new, actor: :auto)
      (1..2).each do |phase|
        PhaseFileManager.new(pipe.phase_path(phase)).write!(data: { 'teams' => [], 'swimmers' => [] }, meta: {})
        pipe.send(:stamp_built!, phase)
      end
      disk_entry = -> { SeasonBoard::DiskIndex.new(season_id: 262, data_dir:).for(fin_id) }
      expect(described_class.edited?(disk_entry.call, facts(source_path: source))).to be(false)

      DataFix::Pipeline.for(source, progress: Import::Progress::Null.new, actor: :operator).mark_edited!(2, action: 'update_phase2_team')
      expect(described_class.edited?(disk_entry.call, facts(source_path: source))).to be(true)
    end

    it 'is true when a verdict records an edit' do
      expect(described_class.edited?(entry, facts(edited_recorded: true))).to be(true)
    end

    it 'is false for a source without phase files' do
      allow(SeasonBoard::PipelineIndex).to receive(:active_source).with(entry).and_return(nil)
      expect(described_class.edited?(entry, facts)).to be(false)
    end

    it 'is true when the check fails (fail closed)' do
      allow(SeasonBoard::PipelineIndex).to receive(:active_source).and_raise(RuntimeError, 'unreadable')
      expect(described_class.edited?(entry, facts)).to be(true)
    end
  end
end
