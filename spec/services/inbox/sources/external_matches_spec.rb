# frozen_string_literal: true

require 'rails_helper'
require_relative '../summary_fixtures'

# 0.20.33: the FICR / Go&Swim listings matched with a board row only by a doubt (probable, ambiguous), until decided.
RSpec.describe Inbox::Sources::ExternalMatches do
  include InboxSummaryFixtures

  let(:summary) do
    board_summary(rows: [board_row_payload('150645', :structure_committed, name: 'Campionato Indoor Master'),
                         board_row_payload('150646', :link_not_crawled, name: 'Trofeo Città di Noci'),
                         board_row_payload('150647', :committed_with_results, name: 'Trofeo con risultati')])
  end
  let(:context) { inbox_context(board_snapshot: summary, now: Time.zone.parse('2026-12-19 10:00')) }

  it 'asks about a probable listing: Confirm (POST, with the row) and "Not this one" (POST)' do
    listing = external_listing!(verdict: 'probable', fin_event_id: '150645', title: 'Indoor open nuoto')
    item = described_class.new.items(context).sole

    expect(item).to have_attributes(key: "external_match:#{listing.id}:150645", band: :acquire, kind: :external_match)
    expect(item.title).to include('FICR', 'Indoor open nuoto', 'Campionato Indoor Master')
    expect(item.detail).to include('22/11/2026', 'Noci')
    expect(item.action).to have_attributes(path: "/season_board/external_listings/#{listing.id}/confirm", http_method: :post,
                                           params: { fin_event_id: '150645' })
    expect(item.secondary_action).to have_attributes(path: "/season_board/external_listings/#{listing.id}/dismiss", http_method: :post)
  end

  # (0.20.39 deferred, E2) the newest MAX_ITEMS doubtful listings all on rows with results must not hide the others
  it 'asks about an older listing of an open row even when the newest ones are all on rows with results' do
    old = external_listing!(verdict: 'probable', fin_event_id: '150646', first_seen_at: Time.zone.parse('2026-12-01 10:00'))
    (described_class::MAX_ITEMS + 2).times do |index|
      external_listing!(verdict: 'probable', fin_event_id: '150647', candidates: ['150647'], first_seen_at: Time.zone.parse('2026-12-18 10:00') + index.minutes)
    end

    expect(described_class.new.items(context).map(&:key)).to eq(["external_match:#{old.id}:150646"])
  end

  it 'asks once per candidate row of an ambiguous listing (rows no longer on the board skipped)' do
    listing = external_listing!(verdict: 'ambiguous', fin_event_id: nil, candidates: %w[150645 150646 999])
    items = described_class.new.items(context)

    expect(items.map(&:key)).to eq(["external_match:#{listing.id}:150645", "external_match:#{listing.id}:150646"])
    expect(items.first.detail).to include('3')
  end

  it 'says when another listing of the same site fits the same meeting (0.20.32 review: both turned probable)' do
    external_listing!(external_id: '1', verdict: 'probable', title: '1a giornata')
    external_listing!(external_id: '2', verdict: 'probable', title: '2a giornata')
    details = described_class.new.items(context).map(&:detail)

    expect(details.size).to eq(2)
    expect(details).to all(include(I18n.t('season_board.external_watch.sites.ficr')))
  end

  it 'asks no more once the row has results (in the DB, on disk or in review)' do
    external_listing!(verdict: 'probable', fin_event_id: '150647')
    expect(described_class.new.items(context)).to eq([])
  end

  it 'leaves out the sure, decided and other-season listings, and needs the ops DB' do
    external_listing!(external_id: '1')
    external_listing!(external_id: '2', verdict: 'probable', status: 'dismissed')
    external_listing!(external_id: '3', verdict: 'probable', season_id: 252)
    expect(described_class.new.items(context)).to eq([])
    expect(described_class.enabled?(inbox_context(ops_available: false))).to be(false)
  end
end
