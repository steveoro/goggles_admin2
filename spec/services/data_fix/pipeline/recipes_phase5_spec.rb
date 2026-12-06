# frozen_string_literal: true

require 'rails_helper'

# (re-import corrections, phase A) The Phase 5 recipe checks the ranks of the staged programs as its LAST step, once
# every binding pass (populate, auto-verify, overwrite refreshes) is done, and returns the rank stats with the others.
RSpec.describe DataFix::Pipeline::Recipes do
  let(:pipeline) do
    instance_double(DataFix::Pipeline, source_path: '/tmp/zz-recipes-lt4.json', season: nil, progress: Import::Progress::Null.new)
  end
  let(:populator) { instance_double(Import::Phase5Populator, populate!: { mir_created: 2, laps_created: 0, errors: [] }) }
  let(:verifier) { instance_double(DataFix::ResultVerifier, verify_all!: { 'verified' => 1 }) }
  let(:rank_stats) { { ranks_recomputed: [], ranks_recomputed_count: 0, ranks_unverified: [], ranks_unverified_count: 0 } }

  before(:each) do
    allow(pipeline).to receive(:phase_path) { |phase| "/tmp/zz-recipes-lt4-phase#{phase}.json" }
    allow(Import::Phase5Populator).to receive(:new).and_return(populator)
    allow(DataFix::ResultVerifier).to receive(:new).and_return(verifier)
  end

  it 'runs the rank step after the overwrite refresh, on a fresh staging, and merges its stats', :aggregate_failures do
    expect(DataFix::OverwriteMetadata).to receive(:refresh_phase5!).with(pipeline).ordered # rubocop:disable RSpec/MessageSpies
    # (C3: the relay overwrite block right after the individual one, before the ranks read both)
    expect(DataFix::OverwriteMetadata).to receive(:refresh_phase5!).with(pipeline, key: DataFix::OverwriteMetadata::RELAY_META_KEY).ordered # rubocop:disable RSpec/MessageSpies
    expect(Import::Phase5Steps::ProgramRanks).to receive(:refresh!).with(pipeline, fresh: true).ordered.and_return(rank_stats) # rubocop:disable RSpec/MessageSpies

    result = described_class.build(pipeline, 5)

    expect(verifier).to have_received(:verify_all!)
    expect(result[:stats]).to include(mir_created: 2, auto_verify: { 'verified' => 1 }, **rank_stats)
  end
end
