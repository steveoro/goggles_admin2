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

  before do
    stub_request(:get, ficr2026).to_return(body: Rails.root.join('spec/fixtures/external_watch/ficr-schedule-2026.json').read)
    stub_request(:get, %r{apinuoto\.ficr\.it/NUO/mpcache-30/get/schedule/2027/}).to_return(body: { data: [] }.to_json)
    stub_request(:get, gas_url).to_return(body: Rails.root.join('spec/fixtures/external_watch/goandswim-eventlist.json').read)
  end

  def run!(rows: [indoor], at: now, **)
    described_class.call(season:, rows:, now: at, **)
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
    run!(rows: [])

    expect(listing('2026/22/2000')).to have_attributes(verdict: 'unmatched', fin_event_id: nil, candidate_ids: [])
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
