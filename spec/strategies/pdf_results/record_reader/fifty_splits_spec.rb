# frozen_string_literal: true

require 'rails_helper'

# 0.20.41 (Steve's ruling of 2026-12-20): a PDF whose splits are taken every 50 m (the Emilia-Romagna 2025 regionals,
# 25 m pool, timing plates on one side only: every 100 m swim prints exactly one split, at 50 m) can print no split on
# a 50 m swim; a time printed there (9 rows of 50 m butterfly, each a little faster than the final) is not a lap.
RSpec.describe PdfResults::RecordReader::FiftySplits, type: :strategy do
  def lap(length, timing, delta = nil) = PdfResults::Records::Lap.new(length:, timing:, delta:, solved: true)

  def result(laps: [], flags: []) = PdfResults::Records::Result.new(name: FFaker::NameIT.name.upcase, timing: "00'35\"00", laps:, flags:)

  def event(length, results, relay: false) = PdfResults::Records::Event.new(title: "#{length} FA", length:, stroke: 'FA', relay:, results:)

  # +count+ results of a 100 m event, each holding +laps+ (a block giving the laps of one result).
  def hundreds(count = described_class::MIN_EVIDENCE, &) = event('100', Array.new(count) { result(laps: yield) })

  let(:printed) { result(laps: [lap(25, "00'32\"72", '32"72')]) }
  let(:plain) { result }

  it 'drops the time printed on a 50 m swim when every 100 m swim prints one split at 50 m, and names it in a warning', :aggregate_failures do
    events = [hundreds { [lap(50, "00'40\"10", '40"10')] }, event('50', [printed, plain])]
    described_class.settle(events)

    expect(printed.laps).to eq([])
    expect(printed.flags.map(&:to_h)).to eq([{ code: :lap_not_a_split, severity: :warn, page: nil,
                                               message: "value printed on a 50 m swim of a meeting with 50 m splits: 00'32\"72 (not a lap)" }])
    expect([plain.laps, plain.flags]).to eq([[], []])
  end

  it 'changes nothing when a 100 m swim prints its splits every 25 m, a relay, or with too little evidence', :aggregate_failures do
    one = -> { [lap(50, "00'40\"10")] }
    cases = {
      'a 100 m swim with 3 splits' => [event('100', [*hundreds(&one).results, result(laps: [lap(25, '19"0'), lap(50, '40"1'), lap(75, '1\'01"0')])])],
      'fewer than MIN_EVIDENCE 100 m swims with a split' => [hundreds(described_class::MIN_EVIDENCE - 1, &one), event('100', [result])],
      'no 100 m event' => [event('200', [result(laps: [lap(50, '40"1'), lap(100, '1\'22"0'), lap(150, '2\'03"0')])])]
    }
    cases.each do |label, events|
      row = result(laps: [lap(25, "00'32\"72")])
      described_class.settle(events + [event('50', [row])])
      expect([label, row.laps.size, row.flags]).to eq([label, 1, []])
    end

    relay_row = result(laps: [lap(50, '31"0')])
    described_class.settle([hundreds(&one), event('4x50', [relay_row], relay: true), event('50', [result])])
    expect(relay_row.laps.size).to eq(1)
  end
end
