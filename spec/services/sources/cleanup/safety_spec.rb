# frozen_string_literal: true

require 'rails_helper'
require_relative 'cleanup_fixtures'

# 0.20.18: the narrower checks of Archive / Move back (Sources::Archive::Run) and the protected names a caller lifts.
RSpec.describe Sources::Cleanup::Safety do
  include CleanupFixtures

  let(:data_dir) { File.realpath(Dir.mktmpdir('cleanup-safety-')) }
  let(:safety) { described_class.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle) }

  before(:each) { FileUtils.rm_f(SeasonBoard::ActivityLog.default_path) }

  after(:each) do
    FileUtils.rm_rf(data_dir)
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
  end

  describe '#busy_base_refusal' do
    it 'refuses a lease, a pending run and a commit in progress, never edits or review' do
      source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'needs_review')
      FactoryBot.create(:ops_phase_verdict, pipeline_source: source, operator_edited_at: Time.current)
      expect(safety.busy_base_refusal('m')).to be_nil
      source.update!(stage: 'committing')
      expect(described_class.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle).busy_base_refusal('m')).to eq(:committing)
      source.update!(stage: 'new', lease_owner: 'job:1', lease_expires_at: 5.minutes.from_now)
      expect(described_class.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle).busy_base_refusal('m')).to eq(:leased)
    end

    it 'refuses a base with a pending run, and answers nil for a base without a row' do
      source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'new')
      Ops::PipelineRun.create!(pipeline_source: source, subject_key: 'm', kind: 'prepare', origin: 'operator', status: 'running')
      expect(safety.busy_base_refusal('m')).to eq(:prepare_busy)
      expect(safety.busy_base_refusal('other')).to be_nil
    end
  end

  describe '#busy_file_refusal' do
    it 'refuses a file named by a pending extraction run, with no age or path rule' do
      pdf = write_file('manifests', 'manifest-m.pdf', '%PDF')
      expect(safety.busy_file_refusal(pdf)).to be_nil
      Ops::PipelineRun.create!(subject_key: 'manifest-m.pdf', kind: 'extract', origin: 'auto', status: 'queued')
      expect(described_class.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle).busy_file_refusal(pdf)).to eq(:busy_activity)
    end

    it 'refuses when the activity log cannot be read' do
      pdf = write_file('manifests', 'manifest-m.pdf', '%PDF')
      File.write(SeasonBoard::ActivityLog.default_path, '{ broken')
      expect(safety.busy_file_refusal(pdf)).to eq(:activity_unreadable)
    end
  end

  describe '#base_refusal: review and edits protect the work in results.new' do
    def fresh = described_class.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle)

    it 'protects a source in review or with edits while its working copy or a step file is in results.new' do
      source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'needs_review')
      write_json('results.new', 'm-lt4-phase1.json', {})
      expect(fresh.base_refusal('m')).to eq(:in_review)
      source.update!(stage: 'new')
      FactoryBot.create(:ops_phase_verdict, pipeline_source: source, operator_edited_at: Time.current)
      expect(fresh.base_refusal('m')).to eq(:edited)
    end

    it 'no longer protects it once that work left results.new (archived, moved by hand); a lease still does' do
      source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'm', stage: 'needs_review')
      FactoryBot.create(:ops_phase_verdict, pipeline_source: source, operator_edited_at: Time.current)
      write_json('results.new', 'm.json', {})
      write_json('results.new', 'm-lt4.orig.json', {})
      write_json('results.done', 'm-lt4-phase1.json', {})
      expect(fresh.base_refusal('m')).to be_nil
      source.update!(lease_owner: 'job:1', lease_expires_at: 5.minutes.from_now)
      expect(fresh.base_refusal('m')).to eq(:leased)
    end
  end

  describe '#file_refusal with allowed_protected' do
    it 'lifts only the protected names it is given' do
      log = age!(write_file('results.new', 'c-lt4.log', 'log'))
      phase = age!(write_json('results.new', 'c-lt4-phase1.json', {}))
      expect(safety.file_refusal(log)).to eq(:commit_log)
      expect(safety.file_refusal(log, allowed_protected: %i[backup_copy commit_log])).to be_nil
      expect(safety.file_refusal(phase, allowed_protected: %i[backup_copy commit_log])).to eq(:phase_file)
    end
  end
end
