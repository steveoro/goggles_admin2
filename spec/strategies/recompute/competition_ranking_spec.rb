# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Recompute::CompetitionRanking do
  # (a result-like row)
  let(:row_class) { Struct.new(:key, :minutes, :seconds, :hundredths, :disqualified, :out_of_race, keyword_init: true) }

  def row(key, seconds, hundredths = 0, **flags)
    row_class.new(key:, minutes: 0, seconds:, hundredths:, disqualified: false, out_of_race: false, **flags)
  end

  describe '.call' do
    it 'ranks the valid entries by time, equal times sharing a rank and the next rank skipped (1, 1, 3)' do
      ranks = described_class.call([[:slow, 3100, true], [:tie_a, 3010, true], [:fast, 2990, true], [:tie_b, 3010, true]])
      expect(ranks).to eq(fast: 1, tie_a: 2, tie_b: 2, slow: 4)
    end

    it 'gives rank 0 to an invalid entry, whatever its time, and to a valid flag with no time', :aggregate_failures do
      ranks = described_class.call([[:dsq_fast, 2000, false], [:first, 3000, true], [:zero, 0, true], [:negative, -5, true], [:nil_time, nil, true]])
      expect(ranks).to eq(dsq_fast: 0, first: 1, zero: 0, negative: 0, nil_time: 0)
    end

    it 'returns an empty Hash for no entries' do
      expect(described_class.call([])).to eq({})
    end

    it 'ranks three equal times 1, 1, 1 and the next one 4' do
      expect(described_class.call([[:a, 100, true], [:b, 100, true], [:c, 100, true], [:d, 101, true]])).to eq(a: 1, b: 1, c: 1, d: 4)
    end
  end

  describe '.for_rows' do
    it 'applies the rule to result-like rows: DSQ with a time, out of race and zero time get 0', :aggregate_failures do
      rows = [row(:second, 31), row(:dsq, 29, disqualified: true), row(:first, 30), row(:out, 28, out_of_race: true),
              row(:no_time, 0), row(:tied, 31), row(:minute, 0, minutes: 1)]
      ranks = described_class.for_rows(rows, &:key)
      expect(ranks).to eq(first: 1, second: 2, tied: 2, minute: 4, dsq: 0, out: 0, no_time: 0)
    end

    it 'keys the ranks by the row itself without a block, and treats a row without out_of_race as in race' do
      plain = Struct.new(:minutes, :seconds, :hundredths, :disqualified).new(0, 30, 0, false)
      expect(described_class.for_rows([plain])).to eq(plain => 1)
    end
  end

  describe '.valid_row? and .hundredths_of' do
    it 'computes the total time and the validity of a row', :aggregate_failures do
      expect(described_class.hundredths_of(row(:a, 2, 5, minutes: 1))).to eq(6205)
      expect(described_class.valid_row?(row(:a, 2))).to be(true)
      expect(described_class.valid_row?(row(:a, 2, disqualified: true))).to be(false)
      expect(described_class.valid_row?(row(:a, 2, out_of_race: true))).to be(false)
      expect(described_class.valid_row?(row(:a, 0))).to be(false)
    end
  end
end
