# frozen_string_literal: true

require 'rails_helper'

# The providers whose crawl passed the parity measure against the result PDFs (backlog K5, docs/crawler/ficr_parity.md,
# docs/crawler/goandswim_parity.md).
RSpec.describe DataFix::CrawlParity do
  it 'lists FICR (0.20.28) and Go&Swim (0.20.29) as passed, no other provider' do
    expect(described_class::PASSED_PROVIDERS).to eq(%w[ficr goandswim])
    expect(described_class.passed?('ficr')).to be(true)
    expect(described_class.passed?('goandswim')).to be(true)
    expect(described_class.passed?('fin')).to be(false)
  end

  # (docs/crawler/goandswim_parity.md: the relays pair with their category, time and swimmers)
  it 'says Go&Swim passed for individual results and relays' do
    expect(described_class.passed?('goandswim', kind: :individual)).to be(true)
    expect(described_class.passed?('goandswim', kind: :relay)).to be(true)
    expect(described_class.passed_url?('https://risultati.goandswim.it/evento/0123456789abcdef0123456789abcdef', kind: :relay)).to be(true)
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
