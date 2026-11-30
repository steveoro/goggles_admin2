# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::CommitSummary do
  let(:pipeline) do
    instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_meta: {}, phase_data: {})
  end
  let(:counts) do
    Hash.new(0).merge(candidate_reassign: 2, candidate_merge: 1, candidate_delete: 3, candidate_ignored: 4,
                      candidate_correction_inactive: 5, candidate_delete_inactive: 6)
  end

  before(:each) do
    planner = instance_double(DataFix::ResultOutcomePlanner, counts:, warnings: [])
    allow(DataFix::ResultOutcomePlanner).to receive(:new).and_return(planner)
  end

  describe 'a malformed overwrite block (the commit preflight blocks it)' do
    let(:pipeline) do
      malformed = { 'individual_result_overwrite' => { 'purge_enabled' => true, 'snapshot' => { 'version' => 9, 'candidates' => [] } } }
      instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_meta: malformed, phase_data: {})
    end

    it 'reads as no overwrite metadata instead of raising' do
      summary = described_class.new(pipeline:, summary: Object.new)
      expect(summary.overwrite_deletions).to eq(0)
      expect(summary.overwrite_breakdown).to include(reassign: 2)
      expect(DataFix::ResultOutcomePlanner).to have_received(:new).with(hash_including(correction_enabled: false, purge_enabled: false,
                                                                                       overwrite_candidates: []))
    end
  end

  describe '#overwrite_breakdown' do
    subject(:breakdown) { described_class.new(pipeline:, summary: Object.new).overwrite_breakdown }

    it 'reports every candidate outcome, including the actions left inactive by a mode switched off' do
      expect(breakdown).to eq(reassign: 2, merge: 1, delete: 3, ignored: 4, correction_inactive: 5, delete_inactive: 6)
    end
  end
end
