# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Regress::Diff, type: :strategy do
  let(:name_a) { "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name}" }
  let(:name_b) { "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name}" }
  let(:a) do
    { 'event' => '100SL', 'gender' => 'M', 'category' => 'M45', 'rank' => 1, 'name' => name_a, 'year' => 1978,
      'team' => 'Team A', 'timing' => "1'02.34", 'disqualified' => false }
  end
  let(:b) do
    { 'event' => '100SL', 'gender' => 'F', 'category' => 'M40', 'rank' => 1, 'name' => name_b, 'year' => 1983,
      'team' => 'Team B', 'timing' => "1'09.80", 'disqualified' => false }
  end

  def summary(rows: [a], flags: { 'lap_sum' => 1 }, **top)
    { 'status' => 'ok', 'profile' => 'fin', 'profile_version' => 4,
      'counts' => { 'events' => 1, 'results' => rows.size, 'relays' => 0, 'errors' => 0, 'warnings' => 1 },
      'flags' => flags, 'rows' => rows }.merge(top.transform_keys(&:to_s))
  end

  def diff(before, after) = described_class.call(before, after)

  it 'is unchanged for two equal summaries, rows in another order' do
    result = diff(summary(rows: [a, b]), summary(rows: [b, a]))
    expect(result.kind).to eq(:unchanged)
    expect([result.header, result.counts, result.flags, result.changed, result.removed, result.added]).to all(be_empty)
  end

  it 'counts the copies of a row: three before, one after leaves two removed' do
    result = diff(summary(rows: [a, a, a]), summary(rows: [a]))
    expect(result.kind).to eq(:changed)
    expect(result.removed).to eq([a, a])
    expect(result.added).to be_empty
    expect(result.counts).to eq('results' => [3, 1])
  end

  it 'pairs the same swimmer of the same event and groups the pair by the fields that changed' do
    moved = a.merge('team' => 'Other', 'rank' => 2)
    expect(diff(summary(rows: [a, b]), summary(rows: [b, moved])).changed).to eq('rank, team' => [[a, moved]])
  end

  it 'pairs by event, year and time when the name changed' do
    renamed = a.merge('name' => 'X Y')
    result = diff(summary(rows: [a]), summary(rows: [renamed]))
    expect(result.changed).to eq('name' => [[a, renamed]])
    expect(result.removed + result.added).to be_empty
  end

  it 'pairs by event and name when the year and the time changed' do
    fixed = a.merge('year' => 1979, 'timing' => "1'02.43")
    expect(diff(summary(rows: [a]), summary(rows: [fixed])).changed.keys).to eq(['timing, year'])
  end

  it 'leaves unpaired rows as removed and added' do
    result = diff(summary(rows: [a]), summary(rows: [b]))
    expect([result.removed, result.added]).to eq([[a], [b]])
    expect(result.changed).to be_empty
  end

  it 'reports the flag changes, a flag missing on one side counting 0' do
    result = diff(summary(flags: { 'duplicate_swim' => 509, 'lap_sum' => 1 }), summary(flags: { 'lap_sum' => 1, 'spill' => 2 }))
    expect(result.flags).to eq('duplicate_swim' => [509, 0], 'spill' => [0, 2])
  end

  it 'reports a new profile version in the header' do
    expect(diff(summary, summary(profile_version: 5)).header).to eq('profile_version' => [4, 5])
  end

  it 'reports an extraction that now fails, with its message, and every row removed' do
    result = diff(summary, { 'status' => 'failed', 'message' => 'boom', 'rows' => [] })
    expect(result.header).to include('status' => %w[ok failed], 'message' => [nil, 'boom'])
    expect(result.removed).to eq([a])
  end

  it 'is new or gone when one side is missing' do
    expect(diff(nil, summary).kind).to eq(:new)
    expect(diff(summary, nil).kind).to eq(:gone)
  end

  it 'compares the failure messages by PDF file name: a PDF archived since the baseline is unchanged' do
    before = { 'status' => 'failed', 'message' => 'Error: /home/x/crawler/data/pdfs/242/a-res.pdf damaged', 'rows' => [] }
    after = { 'status' => 'failed', 'message' => 'Error: a-res.pdf damaged', 'rows' => [] }
    expect(diff(before, after).kind).to eq(:unchanged)
  end

  # (0.20.50) a baseline kept from before 0.20.37 (full paths) whose PDF name holds a space: only the data root cuts it
  it 'cuts the data root of a baseline message whose PDF name holds a space' do
    before = { 'status' => 'failed', 'message' => 'Error: /home/x/crawler/data/pdfs/242/Trofeo Roma-res.pdf damaged', 'rows' => [] }
    after = { 'status' => 'failed', 'message' => 'Error: Trofeo Roma-res.pdf damaged', 'rows' => [] }
    expect(described_class.call(before, after, data_root: '/home/x/crawler/data').kind).to eq(:unchanged)
  end

  it 'cancels the equal rows of a large PDF in linear time' do
    rows = Array.new(20_000) { |index| a.merge('rank' => index, 'timing' => "#{index}.00") }
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = diff(summary(rows:), summary(rows: rows.reverse))
    expect(result.kind).to eq(:unchanged)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1.0
  end
end
