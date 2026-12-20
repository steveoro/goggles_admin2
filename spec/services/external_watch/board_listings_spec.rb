# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ExternalWatch::BoardListings do
  let(:row_struct) { Struct.new(:fin_event_id, :state, :first_date) }

  it 'gives the listings matched with a board row: sure and undecided, confirmed or crawled; never dismissed nor doubtful' do
    sure = external_listing!(external_id: '1')
    confirmed = external_listing!(external_id: '2', verdict: 'probable', status: 'confirmed', fin_event_id: '150121')
    crawled = external_listing!(external_id: '3', site: 'goandswim', status: 'crawled')
    external_listing!(external_id: '4', verdict: 'probable', fin_event_id: '150100')
    external_listing!(external_id: '5', status: 'dismissed', fin_event_id: '150101')
    external_listing!(external_id: '6', verdict: 'unmatched', fin_event_id: nil)
    external_listing!(external_id: '7', season_id: 252)

    expect(described_class.for_board(262).transform_values { |list| list.map(&:id) })
      .to eq('150645' => [sure.id, crawled.id], '150121' => [confirmed.id])
  end

  it 'gives nothing without the ops DB' do
    allow(Ops).to receive(:available?).and_return(false)
    expect(described_class.for_board(262)).to eq({})
  end

  it 'flags a row still without results, one flag per site, and offers the crawl once the meeting has started' do
    listings = [external_listing!(external_id: '1'), external_listing!(external_id: '2', site: 'goandswim', first_date: Date.new(2027, 1, 10))]
    open = row_struct.new('150645', :structure_committed, Date.new(2026, 11, 22))
    done = row_struct.new('150645', :committed_with_results, Date.new(2026, 11, 22))

    expect(described_class.flags_for(open, listings)).to eq(%i[external_ficr external_goandswim])
    expect(described_class.flags_for(done, listings)).to eq([])
    expect(described_class.crawlable(open, listings, today: Date.new(2026, 12, 19)).map(&:site)).to eq(['ficr'])
    expect(described_class.crawlable(done, listings, today: Date.new(2026, 12, 19))).to eq([])
  end

  it 'counts as still without results only the states with no results anywhere' do
    expect(described_class::OPEN_STATES).to contain_exactly(:structure_ready, :manifest_pending, :structure_committed, :crawled_no_manifest,
                                                            :link_not_crawled, :not_linked)
  end
end
