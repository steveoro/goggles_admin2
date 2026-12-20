# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExternalWatch::Sites::GoAndSwim do
  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:url) { 'https://risultati.goandswim.it/GasRestApi/publicevent/geteventlist' }
  let(:fixture) { Rails.root.join('spec/fixtures/external_watch/goandswim-eventlist.json').read }

  before(:each) { stub_request(:get, url).to_return(status: 200, body: fixture) }

  it "lists the events of the season's swimSeasonId, one request" do
    result = described_class.new.listings(season)

    expect(result.error).to be_nil
    expect(result.listings.size).to eq(25)
    expect(result.listings.map(&:season_key).uniq).to eq(['26-27'])
    expect(a_request(:get, url)).to have_been_made.once
  end

  it 'reads one event in full: id, title, dates, no town, a results URL the goandswim kind accepts' do
    listing = described_class.new.listings(season).listings.find { |l| l.title == '22° TROFEO CITTÀ DI RICCIONE' }

    expect(listing).to have_attributes(site: 'goandswim', external_id: a_string_starting_with('cea7cfa8'),
                                       first_date: Date.new(2026, 11, 28), last_date: Date.new(2026, 11, 29), town: nil)
    expect(listing.url).to eq("https://risultati.goandswim.it/evento/#{listing.external_id}")
    expect(Sources::CrawlKinds.valid_url?('goandswim', listing.url)).to be(true)
  end

  it 'strips the titles' do
    expect(described_class.new.listings(season).listings.map(&:title)).to include("2^ Trofeo sotto l'albero di Natale")
  end

  # (0.20.39 deferred, E1) an empty list or a season-key format change is not a quiet season
  it 'gives an error for an empty list and for a list whose season keys are all of another format', :aggregate_failures do
    stub_request(:get, url).to_return(status: 200, body: '[]')
    expect(described_class.new.listings(season)).to have_attributes(listings: [], error: a_string_including('empty list'))

    stub_request(:get, url).to_return(status: 200, body: [{ 'eventId' => 'a1', 'eventDescription' => 'X', 'startDate' => '2026-11-28',
                                                            'swimSeasonId' => '2026/2027' }].to_json)
    expect(described_class.new.listings(season)).to have_attributes(listings: [], error: a_string_including('season keys'))
  end

  it 'stays ok, with no listing, for a list holding other seasons only' do
    stub_request(:get, url).to_return(status: 200, body: [{ 'eventId' => 'a1', 'eventDescription' => 'X', 'startDate' => '2025-11-28',
                                                            'swimSeasonId' => '25-26' }].to_json)
    expect(described_class.new.listings(season)).to have_attributes(listings: [], error: nil)
  end

  it 'gives an error and no listing on an error page, HTML or a non-list answer' do
    [
      -> { stub_request(:get, url).to_return(status: 500, body: 'oops') },
      -> { stub_request(:get, url).to_return(status: 200, body: '<html></html>') },
      -> { stub_request(:get, url).to_return(status: 200, body: { error: 'x' }.to_json) }
    ].each do |stub|
      stub.call
      result = described_class.new.listings(season)

      expect([result.listings, result.error.present?]).to eq([[], true])
    end
  end
end
