# frozen_string_literal: true

require 'rails_helper'

# compare_crawl imported=1 (0.20.28): the crawl side as Data-Fix would store it.
RSpec.describe PdfResults::CrawlComparison::Imported do
  let(:season) { GogglesDb::Season.find(262) } # (2026-10-01..2027-09-30)
  let(:names) { Array.new(4) { "#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name.upcase}" } }
  let(:slower) { "F|#{names[0]}|1990|TEAM A" }
  let(:faster) { "F|#{names[1]}|1990|TEAM B" }
  let(:no_show) { "F|#{names[2]}|1990|TEAM A" }
  let(:older) { "F|#{names[3]}|1962|TEAM B" }
  let(:crawl) do
    {
      'layoutType' => 4, 'meetingURL' => 'https://nuoto.ficr.it/#/NUO/tempi/X/2026/29/27/AAX/1', 'dates' => '2026-11-08',
      'swimmers' => [slower, faster, no_show, older].index_with { |key| swimmer(key) },
      'events' => [{ 'eventCode' => '50SL', 'eventGender' => 'X', 'relay' => false, 'results' => [
        result(slower, '31.00', 'M35'), result(faster, '30.50', nil), result(no_show, nil, 'M35', status: 'NP'),
        result(older, '40.00', 'M60')
      ] }]
    }
  end

  def swimmer(key)
    gender, last, first, year, team = key.split('|')
    { 'lastName' => last, 'firstName' => first, 'gender' => gender, 'year' => year.to_i, 'team' => team }
  end

  def result(key, timing, category, status: nil)
    { 'swimmer' => key, 'team' => key.split('|').last, 'timing' => timing, 'gender' => 'F', 'category' => category,
      'ranking' => nil, 'disqualified' => false, 'status' => status }.compact
  end

  def by_swimmer(data) = data.dig('events', 0, 'results').index_by { |row| row['swimmer'] }

  it 'computes the categories and ranks Data-Fix would store', :aggregate_failures do
    rows = by_swimmer(described_class.call(crawl, season:))

    expect(rows[faster]).to include('category' => 'M35', 'ranking' => 1)
    expect(rows[slower]).to include('category' => 'M35', 'ranking' => 2)
    expect(rows[no_show]['ranking']).to be_nil
    expect(rows[older]).to include('category' => 'M65', 'ranking' => 1)
  end

  it 'keeps the categories of a crawl of relays only (no swimmers to recompute from) and ranks it, with no error' do
    relays = crawl.merge('swimmers' => {}, 'events' => [{ 'eventCode' => '4X50SL', 'eventGender' => 'X', 'relay' => true,
                                                          'results' => [{ 'team' => 'TEAM A', 'timing' => "2'00.00", 'category' => '100-119' }] }])

    expect(described_class.categories_rule(relays, season)).to eq(:no_swimmers)
    expect(described_class.call(relays, season:).dig('events', 0, 'results', 0, 'category')).to eq('100-119')
  end

  it 'tells why the crawl keeps its categories: no meeting date, or nothing to rewrite', :aggregate_failures do
    expect(described_class.categories_rule(crawl, season)).to eq(:recomputed)
    expect(described_class.categories_rule(crawl.merge('dates' => ''), season)).to eq(:no_meeting_date)
    expect(described_class.categories_rule(crawl.merge('meetingURL' => 'https://example.test/x', 'dates' => '2026-11-08')
                                                .tap { |data| data['events'][0]['results'].each { |row| row['category'] = 'M35' } }, season))
      .to eq(:no_rule)
  end

  it 'gives no rank to a row whose category stays blank (Phase 5 computes it from the year of birth)', :aggregate_failures do
    data = crawl.merge('dates' => '')
    rows = by_swimmer(described_class.call(data, season:))

    expect(rows[faster]['category']).to be_nil
    expect(rows[faster]['ranking']).to be_nil
    expect(rows[slower]).to include('category' => 'M35', 'ranking' => 1)
  end

  it 'finds the season of a crawl from its folder, or the given id' do
    expect(described_class.season_for('/x/results.done/262/a-lt4.json')).to eq(season)
    expect(described_class.season_for('/x/scratch/a-lt4.json', '262')).to eq(season)
    expect(described_class.season_for('/x/scratch/a-lt4.json')).to be_nil
  end

  it 'leaves the given crawl untouched' do
    before = crawl.deep_dup
    described_class.call(crawl, season:)
    expect(crawl).to eq(before)
  end
end
