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

  # Relays have measures of their own (relay recall, extra relays, relay time): result recall counts individual
  # results only.
  it 'scores an identical file at 100% on every scored measure' do
    report = described_class.call(truth, truth)
    extras = %i[extra_results relay_extra]
    scored = measures(report).reject { |name, m| extras.include?(name) || m[:status] == :not_scored }
    expect(scored.values.pluck(:pct)).to all(eq(100.0))
    expect(measures(report)[:extra_results][:matched]).to eq(0)
    expect(measures(report)[:result_recall][:total]).to eq(2)
    expect(measures(report)[:relay_recall]).to include(matched: 1, total: 1)
    expect(report[:missing]).to be_empty
  end

  it 'reports a missing result and a missing relay' do
    report = described_class.call(lt4(rossi), truth)
    expect(measures(report)[:result_recall]).to include(matched: 1, total: 2)
    expect(measures(report)[:relay_recall]).to include(matched: 0, total: 1)
    expect(report[:missing].size).to eq(2)
    expect(report[:missing].join).to include('BIANCHI', 'relay TEAM A')
  end

  it 'reports an extra result' do
    extra = result('VERDI PAOLO', 1970, '35.00', rank: 3)
    report = described_class.call(lt4(rossi, bianchi, extra, relays: [relay('TEAM A', '100-119', "1'51.44")]), truth)
    expect(measures(report)[:extra_results]).to include(matched: 1, total: 3)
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

  # pdf_results:compare_crawl (T2): a value the truth leaves empty is not compared, but counted where the candidate has
  # one (a crawl without ranks).
  it 'counts the pairs whose truth has no value where the candidate has one', :aggregate_failures do
    unranked = lt4(rossi.merge('ranking' => nil), bianchi.merge('ranking' => nil, 'timing' => nil))
    report = described_class.call(truth, unranked)
    expect(measures(report)[:rank]).to include(matched: 0, total: 0, no_truth: 2, status: :not_scored)
    expect(measures(report)[:final_time]).to include(matched: 1, total: 1, no_truth: 1)
    expect(measures(report)[:category]).to include(no_truth: 0)
    expect(described_class.format(report)).not_to include('no_truth')
  end

  # The FIN crawl working copies (LT2 converted to LT4) keep a dictionary without 'lastName' / 'firstName' / 'year'
  # ('complete_name', 'year_of_birth', 'gender_type') and their ranks as strings.
  it 'reads a truth whose swimmer dictionary is an LT2 one from its keys, and its ranks printed as strings', :aggregate_failures do
    lt2 = lt4(rossi.merge('ranking' => '1'), bianchi.merge('ranking' => '2'))
    lt2['swimmers'] = lt2['swimmers'].to_h do |key, entry|
      [key, { 'complete_name' => "#{entry['lastName']} #{entry['firstName']}", 'year_of_birth' => entry['year'].to_s, 'gender_type' => 'M' }]
    end
    report = described_class.call(lt4(rossi, bianchi), lt2)
    expect(measures(report)[:result_recall]).to include(matched: 2, total: 2)
    expect(measures(report)[:rank]).to include(matched: 2, total: 2)
    expect(measures(report)[:name_exact]).to include(matched: 2, total: 2)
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

  it 'counts a lap only the candidate has as no truth, leaving the laps percentage as it is' do
    truth_laps = lt4(rossi.merge('laps' => [laps.last]))
    report = described_class.call(lt4(rossi), truth_laps)
    expect(measures(report)[:laps]).to include(matched: 1, total: 1, no_truth: 1, pct: 100.0)
  end

  it 'compares the DSQ flag' do
    dsq = rossi.merge('disqualified' => true)
    report = described_class.call(lt4(dsq), lt4(rossi))
    expect(measures(report)[:dsq]).to include(matched: 0, total: 1)
  end

  # The relay category is no part of the key any more: the crawler files every relay of a FICR event under one
  # category when its category filter fails.
  it 'matches a relay by team, whatever its category, and scores its time' do
    other = lt4(relays: [relay('Team  A', '120-159', "1'51.45"), relay('TEAM B', '100-119', "2'00.00", rank: 2)])
    report = described_class.call(other, truth)
    expect(measures(report)[:relay_recall]).to include(matched: 1, total: 1)
    expect(measures(report)[:relay_extra]).to include(matched: 1, total: 2)
    expect(measures(report)[:relay_time]).to include(matched: 0, total: 1)
    expect(measures(report)[:result_recall]).to include(matched: 0, total: 2)
    expect(measures(report)[:name_prefix][:total]).to eq(0)
  end

  # GoAndSwim prints a team's no-show relay of a band the crawl leaves out: it must not take the relay of another band.
  it 'pairs the relays of one team with the one of their category first, the others after' do
    truths = [relay('TEAM A', '80-99', "2'02.48"), relay('TEAM A', '100-119', "2'00.27")]
    no_show = relay('TEAM A', '160-199', nil).merge('ranking' => nil)
    report = described_class.call(lt4(relays: [no_show] + truths), lt4(relays: truths))
    expect(measures(report)[:relay_recall]).to include(matched: 2, total: 2)
    expect(measures(report)[:relay_extra]).to include(matched: 1, total: 3)
    expect(measures(report)[:relay_time]).to include(matched: 2, total: 2)
  end

  it 'matches a relay by its relay name, a truncated one included, before its team' do
    relays = [relay('CLUB NUOTO 2', '100-119', "1'51.44"), relay('CLUB NUOTO 1', '100-119', "2'00.00", rank: 2)]
    printed = [relay('CLUB NUOTO', '100-119', "2'00.00").merge('relay_name' => 'CLUB NUOTO 1'),
               relay('CLUB NUOTO', '100-119', "1'51.44").merge('relay_name' => 'CLUB NUOTO 2')]
    report = described_class.call(lt4(relays: printed), lt4(relays:))
    expect(measures(report)[:relay_recall]).to include(matched: 2, total: 2)
    expect(measures(report)[:relay_time]).to include(matched: 2, total: 2)
  end

  it 'matches events by code alone and scores the gender on its own' do
    female = rossi.merge('swimmer' => 'F|ROSSI|MARIO ALBERTO|1990|TEAM A')
    candidate = { 'events' => [{ 'eventCode' => '50SL', 'eventGender' => 'F', 'results' => [female] },
                               { 'eventCode' => '50SL', 'eventGender' => 'M', 'results' => [bianchi] }] }
    report = described_class.call(candidate, lt4(rossi, bianchi))
    expect(measures(report)[:result_recall]).to include(matched: 2, total: 2)
    expect(measures(report)[:gender]).to include(matched: 1, total: 2)
    expect(report[:mismatches]).to include(include(measure: :gender, field: 'gender', truth: 'M', candidate: 'F'))
  end

  it 'counts the truth laps missing on the candidate side in the laps recall only' do
    candidate = lt4(rossi.merge('laps' => [{ 'distance' => '25m', 'timing' => '14.00' }]))
    report = described_class.call(candidate, lt4(rossi))
    expect(measures(report)[:laps]).to include(matched: 1, total: 1)
    expect(measures(report)[:laps_recall]).to include(matched: 1, total: 2)
  end

  it 'counts the truth disqualifications the candidate flags' do
    dsq = rossi.merge('disqualified' => true)
    report = described_class.call(lt4(dsq), lt4(dsq))
    expect(measures(report)[:dsq_recall]).to include(matched: 1, total: 1)
    expect(described_class.call(lt4(rossi), lt4(dsq))[:measures][:dsq_recall]).to include(matched: 0, total: 1)
  end

  it 'keeps every sample with limit nil, the first ones only otherwise' do
    swimmers = (1..3).map { |idx| result("NERI LUCA#{'A' * idx}", 1970 + idx, '40.00', rank: idx) }
    expect(described_class.call(lt4, lt4(*swimmers), limit: 2)[:missing].size).to eq(2)
    expect(described_class.call(lt4, lt4(*swimmers), limit: nil)[:missing].size).to eq(3)
  end

  it 'formats a compact table with the targets of the plan, flagging a measure below its target' do
    bare = lt4(result('ROSSI MARIO ALBERTO', 1990, '30.10', rank: 1))
    text = described_class.format(described_class.call(bare, bare))
    expect(text).to include('Result recall', 'n/s', '>= 99.0')
    missing = described_class.format(described_class.call(lt4(rossi), truth))
    expect(missing).to include('Missing (first 2):')
    expect(missing.lines.find { |line| line.start_with?('Result recall') }).to end_with(">= 99.0 below\n")
  end
end
