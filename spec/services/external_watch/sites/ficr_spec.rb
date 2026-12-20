# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExternalWatch::Sites::Ficr do
  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:fixture) { Rails.root.join('spec/fixtures/external_watch/ficr-schedule-2026.json').read }
  let(:url2026) { 'https://apinuoto.ficr.it/NUO/mpcache-30/get/schedule/2026/*/*' }
  let(:url2027) { 'https://apinuoto.ficr.it/NUO/mpcache-30/get/schedule/2027/*/*' }

  before(:each) do
    stub_request(:get, url2026).to_return(status: 200, body: fixture, headers: { 'Content-Type' => 'application/json' })
    stub_request(:get, url2027).to_return(status: 200, body: { code: 200, status: true, message: '', data: [] }.to_json)
  end

  it 'lists the events of the season (both years, dates inside the season), one request per year' do
    result = described_class.new.listings(season)

    expect(result.error).to be_nil
    expect(result.listings.size).to eq(17)
    expect(result.listings.map(&:site).uniq).to eq(['ficr'])
    expect(a_request(:get, url2026)).to have_been_made.once
    expect(a_request(:get, url2027)).to have_been_made.once
  end

  it 'reads one event in full: ids, title decoded once more, town and both dates, a results URL the ficr kind accepts' do
    listing = described_class.new.listings(season).listings.find { |l| l.external_id == '2026/29/27' }

    expect(listing).to have_attributes(title: '25°Trofeo Master Città di Verolanuova', town: 'Verolanuova',
                                       first_date: Date.new(2026, 10, 25), last_date: Date.new(2026, 10, 25), season_key: '2026')
    expect(listing.url).to start_with('https://nuoto.ficr.it/#/NUO/programma/').and(end_with('/2026/29/27'))
    expect(Sources::CrawlKinds.valid_url?('ficr', listing.url)).to be(true)
  end

  it 'keeps a title already in UTF-8 as it is' do
    titles = described_class.new.listings(season).listings.map(&:title)

    expect(titles).to include("17° TROFEO MASTER CITTA' DI SARONNO", "XXI Meeting della Solidarieta'")
  end

  it 'reads a meeting over two days from the place line' do
    listing = described_class.new.listings(season).listings.find { |l| l.title == 'Swim Mi Cup X-Master 2026' }

    expect([listing.first_date, listing.last_date]).to eq([Date.new(2026, 12, 19), Date.new(2026, 12, 20)])
  end

  # (0.20.39 deferred, E1) the place line and 'Data' disagree: the listing spans both, so the matcher sees either day
  it 'spans both the place dates and the Data date when they disagree' do
    entry = { 'Year' => 2026, 'TeamCode' => 7, 'ID' => 3, 'Data' => '15/11/2026', 'Place' => 'Noci,  Dal 22/11/2026 al 22/11/2026',
              'Description' => '3° Trofeo Noci' }
    stub_request(:get, url2026).to_return(status: 200, body: { code: 200, status: true, message: '', data: [entry] }.to_json)
    listing = described_class.new.listings(season).listings.sole

    expect([listing.first_date, listing.last_date]).to eq([Date.new(2026, 11, 15), Date.new(2026, 11, 22)])
  end

  # (final review of 0.20.40) the season is told by the place dates, as before: a 'Data' before the season does not
  # drop a meeting held in it
  it 'keeps in the season a meeting whose place dates are in it, its Data before the season start' do
    entry = { 'Year' => 2026, 'TeamCode' => 7, 'ID' => 4, 'Data' => '30/08/2026', 'Place' => 'Noci,  Dal 05/09/2026 al 05/09/2026',
              'Description' => '1° Trofeo di Settembre' }
    stub_request(:get, url2026).to_return(status: 200, body: { code: 200, status: true, message: '', data: [entry] }.to_json)
    listing = described_class.new.listings(season).listings.sole

    expect([listing.first_date, listing.last_date]).to eq([Date.new(2026, 8, 30), Date.new(2026, 9, 5)])
  end

  it 'gives an error and no listing when a year answers an error page, HTML or nothing' do
    [
      -> { stub_request(:get, url2027).to_return(status: 503, body: 'down') },
      -> { stub_request(:get, url2027).to_return(status: 200, body: '<html>maintenance</html>') },
      -> { stub_request(:get, url2027).to_timeout },
      -> { stub_request(:get, url2027).to_return(status: 200, body: { code: 500, data: nil }.to_json) }
    ].each do |stub|
      stub.call
      result = described_class.new.listings(season)

      expect(result.listings).to eq([])
      expect(result.error).to include('2027')
    end
  end
end
