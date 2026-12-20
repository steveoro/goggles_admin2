# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExternalWatch::Run do
  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:row) { Struct.new(:fin_event_id, :first_date, :last_date, :name, :place) }
  let(:indoor) { row.new('150645', Date.new(2026, 11, 22), Date.new(2026, 11, 22), 'Campionato Indoor', 'Noci (BA)') }
  let(:saronno) { row.new('150096', Date.new(2026, 11, 8), Date.new(2026, 11, 8), '17° Trofeo Città di Saronno', 'Saronno (VA)') }
  let(:now) { Time.zone.local(2026, 12, 19, 22, 0) }
  let(:ficr2026) { %r{apinuoto\.ficr\.it/NUO/mpcache-30/get/schedule/2026/} }
  let(:gas_url) { ExternalWatch::Sites::GoAndSwim::LIST_URL }

  before(:each) do
    stub_request(:get, ficr2026).to_return(body: Rails.root.join('spec/fixtures/external_watch/ficr-schedule-2026.json').read)
    stub_request(:get, %r{apinuoto\.ficr\.it/NUO/mpcache-30/get/schedule/2027/}).to_return(body: { data: [] }.to_json)
    stub_request(:get, gas_url).to_return(body: Rails.root.join('spec/fixtures/external_watch/goandswim-eventlist.json').read)
  end

  def run!(rows: [indoor], at: now, **options)
    described_class.call(season:, rows:, now: at, **options)
  end

  def listing(id) = Ops::ExternalListing.find_by(site: 'ficr', external_id: id)

  it 'stores every listing of the season with its verdict, and sums up each site' do
    summary = run!

    expect(summary.error).to be_nil
    expect(summary.sites.map { |site| [site.site, site.listings, site.error] }).to eq([['ficr', 17, nil], ['goandswim', 25, nil]])
    expect(summary.sites.first.sure).to eq(1)
    expect(listing('2026/22/2000')).to have_attributes(verdict: 'sure', fin_event_id: '150645', candidate_ids: ['150645'],
                                                       status: 'new', season_id: 262, town: 'Noci', first_seen_at: now, last_seen_at: now)
    expect(listing('2026/67/10621')).to have_attributes(verdict: 'unmatched', fin_event_id: nil)
  end

  # E1 final review, Important 2: two listings of one site are never both sure on one row.
  describe 'two listings of one site on one row (0.20.32 review)' do
    let(:campania) { row.new('150301', Date.new(2027, 2, 21), Date.new(2027, 2, 21), 'Campionato Regionale Master Campania', 'Napoli') }

    def ficr_entry(id, title, date) = { Year: 2027, TeamCode: 50, ID: id, Description: title, Data: date, Place: "Napoli,  Dal #{date} al #{date}" }

    before(:each) do
      stub_request(:get, %r{apinuoto\.ficr\.it/NUO/mpcache-30/get/schedule/2027/})
        .to_return(body: { data: [ficr_entry(1, 'Campionato Regionale Master Campania - 1a giornata', '21/02/2027'),
                                  ficr_entry(2, 'Campionato Regionale Master Campania - 2a giornata', '22/02/2027')] }.to_json)
    end

    def ficr_listing(id) = Ops::ExternalListing.find_by(site: 'ficr', external_id: "2027/50/#{id}")

    it 'turns both probable, so the operator says which one is the meeting' do
      summary = run!(rows: [campania], sites: %w[ficr])

      expect([ficr_listing(1), ficr_listing(2)].map { |rec| [rec.verdict, rec.fin_event_id] }).to eq([%w[probable 150301]] * 2)
      expect(summary.sites.first).to have_attributes(sure: 0, probable: 2)
    end

    it 'turns probable a new sure listing on a row that already has a confirmed one of the same site' do
      run!(rows: [campania], sites: %w[ficr])
      ficr_listing(1).update!(status: 'confirmed', decided_at: now)
      ficr_listing(2).update!(status: 'dismissed', decided_at: now)
      Ops::ExternalListing.where(external_id: '2027/50/2').delete_all

      run!(rows: [campania], sites: %w[ficr], at: now + 1.day)

      expect(ficr_listing(2)).to have_attributes(verdict: 'probable', fin_event_id: '150301', status: 'new')
      expect(ficr_listing(1)).to have_attributes(verdict: 'probable', status: 'confirmed')
    end
  end

  it 're-scores the undecided listings at the next run (a row that appeared meanwhile) and keeps the decided ones' do
    run!
    listing('2026/22/2000').update!(status: 'dismissed', decided_at: now)
    later = now + 1.day

    run!(rows: [saronno], at: later)

    expect(listing('2026/67/10621')).to have_attributes(verdict: 'sure', fin_event_id: '150096', first_seen_at: now, last_seen_at: later)
    expect(listing('2026/22/2000')).to have_attributes(verdict: 'sure', fin_event_id: '150645', status: 'dismissed', last_seen_at: later)
  end

  it 'turns a sure listing whose row is gone back to unmatched' do
    run!
    run!(rows: [saronno])

    expect(listing('2026/22/2000')).to have_attributes(verdict: 'unmatched', fin_event_id: nil, candidate_ids: [])
  end

  # (0.20.39 deferred, E1) an empty board (no FIN rows: a failed or missing summary) is no evidence against a match
  it 'keeps the verdicts of the undecided listings when the board has no FIN rows, and stores a new listing unmatched', :aggregate_failures do
    run!(sites: %w[ficr])
    Ops::ExternalListing.where(site: 'ficr', external_id: '2026/67/10621').delete_all

    run!(rows: [], at: now + 1.day, sites: %w[ficr])

    expect(listing('2026/22/2000')).to have_attributes(verdict: 'sure', fin_event_id: '150645', candidate_ids: ['150645'], last_seen_at: now + 1.day)
    expect(listing('2026/67/10621')).to have_attributes(verdict: 'unmatched', first_seen_at: now + 1.day)
  end

  # (0.20.39 deferred, E1) one site failing to save never hides the other's outcome
  it 'sums up each site on its own when the second one fails to save', :aggregate_failures do
    allow(Ops::ExternalListing).to receive(:find_or_initialize_by).and_call_original
    allow(Ops::ExternalListing).to receive(:find_or_initialize_by).with(hash_including(site: 'goandswim')).and_raise(ActiveRecord::StatementInvalid,
                                                                                                                     'disk I/O error')

    summary = run!

    expect(summary.error).to be_nil
    expect(summary.ok?).to be(false)
    expect(summary.sites.map { |site| [site.site, site.listings, site.error.present?] }).to eq([['ficr', 17, false], ['goandswim', 0, true]])
    expect(summary.sites.last.error).to include('disk I/O error')
  end

  it 'keeps the stored listings of a site that fails, and says why' do
    run!
    stub_request(:get, ficr2026).to_return(status: 503)

    summary = run!(rows: [], at: now + 1.day)

    expect(summary.sites.first).to have_attributes(site: 'ficr', error: a_string_including('2026', '503'))
    expect(listing('2026/22/2000')).to have_attributes(verdict: 'sure', last_seen_at: now)
  end

  it 'reuses an answer younger than reuse_within instead of asking the site again' do
    run!
    run!(at: now + 5.minutes, reuse_within: 10.minutes)

    expect(a_request(:get, ficr2026)).to have_been_made.once
    expect(a_request(:get, gas_url)).to have_been_made.once
    expect(listing('2026/22/2000').last_seen_at).to eq(now + 5.minutes)
  end

  # (0.20.39 deferred, E1) an answer without listings for the season is asked again (a site or format hiccup)
  it 'never reuses a stored answer without listings' do
    other_season = [{ 'eventId' => 'a1', 'eventDescription' => 'X', 'startDate' => '2025-11-28', 'swimSeasonId' => '25-26' }]
    stub_request(:get, gas_url).to_return(body: other_season.to_json)
    expect(run!(sites: %w[goandswim]).sites.first).to have_attributes(listings: 0, error: nil)
    stub_request(:get, gas_url).to_return(body: Rails.root.join('spec/fixtures/external_watch/goandswim-eventlist.json').read)
    summary = run!(at: now + 5.minutes, reuse_within: 10.minutes, sites: %w[goandswim])

    expect([summary.sites.first.reused, summary.sites.first.listings]).to eq([false, 25])
  end

  it 'asks again when the stored answer is older' do
    run!
    run!(at: now + 11.minutes, reuse_within: 10.minutes)

    expect(a_request(:get, gas_url)).to have_been_made.twice
  end

  it 'reads only the sites asked for' do
    run!(sites: %w[goandswim])

    expect(a_request(:get, ficr2026)).not_to have_been_made
  end

  it 'does nothing without the ops DB and says so' do
    allow(Ops).to receive(:available?).and_return(false)

    summary = run!

    expect(summary.error).to be_present
    expect(a_request(:get, gas_url)).not_to have_been_made
  end
end
