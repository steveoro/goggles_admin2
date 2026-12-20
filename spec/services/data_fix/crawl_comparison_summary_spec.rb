# frozen_string_literal: true

require 'rails_helper'

# 0.20.34 (W7): the PDF against the crawl of the same meeting, shown by the Step 1 source card.
RSpec.describe DataFix::CrawlComparisonSummary do
  let(:folder) { Pathname.new(Dir.mktmpdir('crawl-comparison-summary-')) }
  let(:pdf_lt4) { folder.join('m-res-lt4.json').to_s }
  let(:crawl) { folder.join('ficr-lt4.json').to_s }
  let(:cache) { ActiveSupport::Cache::MemoryStore.new }
  let(:report) do
    PdfResults::CrawlComparison::Report.new(
      rows: { 'Individual results' => { pdf: 10, crawl: 11, paired: 9, only_pdf: 1, only_crawl: 2 },
              'Relays' => { pdf: 0, crawl: 0, paired: 0, only_pdf: 0, only_crawl: 0 } },
      fields: { 'time' => { compared: 9, equal: 7, different: 2, pdf_empty: 0, crawl_empty: 0 },
                'team' => { compared: 9, equal: 9, different: 0, pdf_empty: 0, crawl_empty: 0 } },
      differences: [], only_pdf: [], only_crawl: [], notes: []
    )
  end

  before(:each) do
    File.write(pdf_lt4, '{"layoutType":4,"events":[]}')
    File.write(crawl, '{"layoutType":4,"events":[]}')
    allow(PdfResults::CrawlComparison).to receive(:call).and_return(report)
  end

  after(:each) { FileUtils.rm_rf(folder) }

  def summary = described_class.call(pdf_lt4_path: pdf_lt4, crawl_path: crawl, cache:)

  it 'sums up the rows and the fields that differ, with the full text report' do
    expect(summary).to have_attributes(rows: report.rows['Individual results'], different: { 'time' => 2 })
    expect(summary.text).to include('Rows', 'Field')
  end

  it 'compares a pair of file versions once, and again after one of them changed' do
    2.times { summary }
    expect(PdfResults::CrawlComparison).to have_received(:call).once
    File.write(crawl, '{"layoutType":4,"events":[],"x":1}')
    summary
    expect(PdfResults::CrawlComparison).to have_received(:call).twice
  end

  # 0.20.37 changed the report (cut names equal, PDF-only laps counted): a card cached before must not keep the old counts.
  it 'compares again when the report version of PdfResults::CrawlComparison changes' do
    summary
    stub_const('PdfResults::CrawlComparison::REPORT_VERSION', PdfResults::CrawlComparison::REPORT_VERSION + 1)
    summary
    expect(PdfResults::CrawlComparison).to have_received(:call).twice
  end

  it 'gives nil when a file is missing or the comparison fails (never raises)' do
    expect(described_class.call(pdf_lt4_path: folder.join('none.json').to_s, crawl_path: crawl, cache:)).to be_nil
    allow(PdfResults::CrawlComparison).to receive(:call).and_raise(KeyError, 'events')
    expect(summary).to be_nil
  end

  # (0.20.39 deferred, E3) the stepper renders the card on every step page: a failing pair is not compared again
  it 'remembers a failing comparison for the same pair of file versions' do
    allow(PdfResults::CrawlComparison).to receive(:call).and_raise(KeyError, 'events')
    2.times { expect(summary).to be_nil }
    expect(PdfResults::CrawlComparison).to have_received(:call).once
  end
end
