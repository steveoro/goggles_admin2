# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Phase5Steps::RankAssigner do
  describe '.source_rank' do
    it 'reads the first printed rank of an individual row (ranking, rank, position, pos)', :aggregate_failures do
      expect(described_class.source_rank({ 'ranking' => '2', 'rank' => '5' })).to eq([2, false])
      expect(described_class.source_rank({ 'position' => 4 })).to eq([4, false])
      expect(described_class.source_rank({ 'pos' => '7' })).to eq([7, false])
      expect(described_class.source_rank({})).to eq([0, false])
    end

    it 'marks a printed rank that is not a number' do
      expect(described_class.source_rank({ 'rank' => 'SQ' })).to eq([0, true])
    end

    it "ignores 'position' for a relay row (as the relay staging always did)" do
      expect(described_class.source_rank({ 'position' => 4 }, relay: true)).to eq([0, false])
    end
  end

  describe '.computed_ranks?' do
    it 'is true only for the events marked heat or event', :aggregate_failures do
      expect(described_class.computed_ranks?('ranks' => 'heat')).to be(true)
      expect(described_class.computed_ranks?('ranks' => 'event')).to be(true)
      expect(described_class.computed_ranks?({})).to be(false)
    end
  end

  it 'is the same constant the populator exposes' do
    expect(Import::Phase5Populator::COMPUTED_RANK_SCOPES).to equal(described_class::COMPUTED_RANK_SCOPES)
  end

  it 'keeps the binding version reachable from the populator' do
    expect(Import::Phase5Populator::BINDING_VERSION).to eq(Import::Phase5Steps::IndividualBinder::BINDING_VERSION)
  end
end
