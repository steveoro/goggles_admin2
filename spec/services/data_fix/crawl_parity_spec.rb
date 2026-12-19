# frozen_string_literal: true

require 'rails_helper'

# The providers whose crawl passed the parity measure against the result PDFs (backlog K5, docs/crawler/ficr_parity.md).
RSpec.describe DataFix::CrawlParity do
  it 'lists FICR as passed (0.20.28) and Go&Swim not yet' do
    expect(described_class::PASSED_PROVIDERS).to eq(%w[ficr])
    expect(described_class.passed?('ficr')).to be(true)
    expect(described_class.passed?('goandswim')).to be(false)
  end

  # (docs/crawler/ficr_parity.md: FICR relays come without a category, Data-Fix cannot stage them)
  it 'says FICR passed for individual results only, not for relays' do
    expect(described_class.passed?('ficr', kind: :individual)).to be(true)
    expect(described_class.passed?('ficr', kind: :relay)).to be(false)
    expect(described_class.passed_url?('https://nuoto.ficr.it/#/NUO/tempi/X/2026/29/27/AAX/1', kind: :relay)).to be(false)
  end

  it 'tells whether the crawl at a URL comes from a passed provider' do
    expect(described_class.passed_url?('https://nuoto.ficr.it/#/NUO/tempi/X/2026/29/27/AAX/1')).to be(true)
    expect(described_class.passed_url?('https://www.federnuoto.it/home/master/circuito-supermaster/riepilogo-eventi.html')).to be(false)
    expect(described_class.passed_url?(nil)).to be(false)
  end
end
