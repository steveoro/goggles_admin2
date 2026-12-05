# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Scoring do
  def result(name, year, timing, rank:, laps: nil, team: 'TEAM A', category: 'M30', dsq: false) # rubocop:disable Metrics/ParameterLists
    last, first = name.split(' ', 2)
    {
      'ranking' => rank, 'team' => team, 'timing' => timing, 'category' => category, 'disqualified' => dsq,
      'swimmer' => "M|#{last}|#{first}|#{year}|#{team}", 'laps' => laps || []
    }
  end

  def relay(team, category, timing, rank: 1)
    { 'relay' => true, 'ranking' => rank, 'team' => team, 'timing' => timing, 'category' => category,
      'disqualified' => false, 'relay_name' => team }
  end

  def lt4(*results, relays: [])
    swimmers = results.to_h do |r|
      _g, last, first, year, team = r['swimmer'].split('|')
      [r['swimmer'], { 'lastName' => last, 'firstName' => first, 'year' => year.to_i, 'team' => team }]
    end
    events = [{ 'eventCode' => '50SL', 'eventGender' => 'X', 'eventLength' => '50', 'eventStroke' => 'SL', 'relay' => false,
                'results' => results }]
    events << { 'eventCode' => '4X50SL', 'eventGender' => 'X', 'relay' => true, 'results' => relays } if relays.any?
    { 'swimmers' => swimmers, 'events' => events }
  end

  let(:laps) { [{ 'distance' => '25m', 'timing' => '14.00' }, { 'distance' => '50m', 'timing' => '30.10' }] }
  let(:rossi) { result('ROSSI MARIO ALBERTO', 1990, '30.10', rank: 1, laps: laps) }
  let(:bianchi) { result('BIANCHI LUCA', 1985, "1'02.30", rank: 2, laps: laps, category: 'M35') }
  let(:truth) { lt4(rossi, bianchi, relays: [relay('TEAM A', '100-119', "1'51.44")]) }

  def measures(report) = report[:measures]

  def pct(report, name) = measures(report)[name][:pct]

  it 'scores an identical file at 100% on every scored measure' do
    report = described_class.call(truth, truth)
    scored = measures(report).reject { |name, m| name == :extra_results || m[:status] == :not_scored }
    expect(scored.values.pluck(:pct)).to all(eq(100.0))
    expect(measures(report)[:extra_results][:matched]).to eq(0)
    expect(measures(report)[:result_recall][:total]).to eq(3)
    expect(report[:missing]).to be_empty
  end

  it 'reports a missing result' do
    report = described_class.call(lt4(rossi), truth)
    expect(measures(report)[:result_recall]).to include(matched: 1, total: 3)
    expect(report[:missing].size).to eq(2)
    expect(report[:missing].join).to include('BIANCHI')
  end

  it 'reports an extra result' do
    extra = result('VERDI PAOLO', 1970, '35.00', rank: 3)
    report = described_class.call(lt4(rossi, bianchi, extra, relays: [relay('TEAM A', '100-119', "1'51.44")]), truth)
    expect(measures(report)[:extra_results]).to include(matched: 1, total: 4)
    expect(report[:extra].join).to include('VERDI')
    expect(pct(report, :result_recall)).to eq(100.0)
  end

  it 'reports a wrong final time and normalises equivalent notations' do
    wrong = bianchi.merge('timing' => "1'02.31")
    report = described_class.call(lt4(rossi, wrong), truth)
    expect(measures(report)[:final_time]).to include(matched: 1, total: 2)
    expect(report[:mismatches].first).to include(field: 'timing')

    same = bianchi.merge('timing' => '1:02.30')
    expect(pct(described_class.call(lt4(rossi, same), truth), :final_time)).to eq(100.0)
  end

  it 'matches a truncated name by prefix but not exactly' do
    cut = result('ROSSI MARIO ALB', 1990, '30.10', rank: 1, laps: laps)
    report = described_class.call(lt4(cut, bianchi, relays: [relay('TEAM A', '100-119', "1'51.44")]), truth)
    expect(pct(report, :result_recall)).to eq(100.0)
    expect(measures(report)[:name_prefix]).to include(matched: 2, total: 2)
    expect(measures(report)[:name_exact]).to include(matched: 1, total: 2)
  end

  it 'accepts a candidate swimmer key without gender' do
    no_gender = rossi.merge('swimmer' => '|ROSSI|MARIO ALBERTO|1990|TEAM A')
    short = rossi.merge('swimmer' => 'ROSSI|MARIO ALBERTO|1990|TEAM A')
    [no_gender, short].each do |variant|
      candidate = { 'events' => [{ 'eventCode' => '50SL', 'eventGender' => 'X', 'results' => [variant] }] }
      report = described_class.call(candidate, lt4(rossi))
      expect(measures(report)[:result_recall]).to include(matched: 1, total: 1)
      expect(measures(report)[:name_exact]).to include(matched: 1, total: 1)
    end
  end

  it 'does not match a different year of birth' do
    other = result('ROSSI MARIO ALBERTO', 1991, '30.10', rank: 1)
    report = described_class.call(lt4(other), lt4(rossi))
    expect(measures(report)[:result_recall]).to include(matched: 0, total: 1)
  end

  it 'marks laps as not scored when the truth has none' do
    bare = lt4(result('ROSSI MARIO ALBERTO', 1990, '30.10', rank: 1))
    report = described_class.call(truth, bare)
    expect(measures(report)[:laps]).to include(status: :not_scored, pct: nil)
    expect(pct(report, :final_time)).to eq(100.0)
  end

  it 'scores laps present on both sides only' do
    candidate = lt4(rossi.merge('laps' => [{ 'distance' => '25m', 'timing' => '14.01' }]))
    report = described_class.call(candidate, lt4(rossi))
    expect(measures(report)[:laps]).to include(matched: 0, total: 1)
  end

  it 'compares the DSQ flag' do
    dsq = rossi.merge('disqualified' => true)
    report = described_class.call(lt4(dsq), lt4(rossi))
    expect(measures(report)[:dsq]).to include(matched: 0, total: 1)
  end

  it 'matches a relay by team and category' do
    other = lt4(relays: [relay('Team  A', '100-119', "1'51.44"), relay('TEAM B', '100-119', "2'00.00", rank: 2)])
    report = described_class.call(other, truth)
    expect(measures(report)[:result_recall]).to include(matched: 1, total: 3)
    expect(measures(report)[:extra_results]).to include(matched: 1, total: 2)
    expect(measures(report)[:name_prefix][:total]).to eq(0)
  end

  it 'formats a compact table' do
    bare = lt4(result('ROSSI MARIO ALBERTO', 1990, '30.10', rank: 1))
    text = described_class.format(described_class.call(bare, bare))
    expect(text).to include('Result recall', 'n/s')
    expect(described_class.format(described_class.call(lt4(rossi), truth))).to include('Missing (first 2):')
  end
end
