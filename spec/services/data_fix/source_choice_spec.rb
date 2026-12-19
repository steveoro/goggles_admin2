# frozen_string_literal: true

require 'rails_helper'

# 0.20.31: the source rule of a board row holding a linked provider crawl (docs/plans/ficr-crawl-fallback-design.md, K6).
RSpec.describe DataFix::SourceChoice do
  def reading(status, errors: 0, name: 'meet-res.pdf')
    lt4_path = status == :ok ? "/d/results.new/262/#{name.sub('.pdf', '-lt4.json')}" : nil
    described_class::Reading.new(pdf_path: "/d/pdfs/262/#{name}", status:, errors:, lt4_path:)
  end

  def crawl(provider = 'ficr')
    SeasonBoard::DiskIndex::Source.new(base: 'ficr', lt2_path: nil, lt4_path: '/d/results.new/262/ficr-lt4.json', has_results: true, meeting_only: false,
                                       phase: nil, phase_paths: {}, mtime: Time.current, provider:)
  end

  def choose(readings, with: crawl) = described_class.call(readings:, crawl: with)

  it 'covers only a row with a linked provider crawl' do
    expect(choose([reading(:ok)], with: nil)).to be_nil
  end

  it 'keeps a good PDF reading (no validation error), whatever else is there' do
    choice = choose([reading(:no_profile, name: 'a.pdf'), reading(:ok, name: 'b.pdf')])
    expect(choice).to have_attributes(source: :pdf, reason: :pdf_ok, pdf_path: '/d/pdfs/262/b.pdf', crawl_path: '/d/results.new/262/ficr-lt4.json',
                                      pdf_checked: true)
    expect(choice).to be_pdf
    expect(choice.results_path).to eq('/d/results.new/262/b-lt4.json')
  end

  it 'takes a reading whose error count is unknown for a good one (the PDF stays first)' do
    expect(choose([reading(:ok, errors: nil)])).to have_attributes(source: :pdf, reason: :pdf_ok, pdf_checked: false)
  end

  it 'prepares nothing while a PDF of the row is not read yet' do
    expect(choose([reading(:failed, name: 'a.pdf'), reading(:unread, name: 'b.pdf')]))
      .to have_attributes(source: :none, reason: :pdf_unread, pdf_path: '/d/pdfs/262/b.pdf')
  end

  {
    [[:ok, 3]] => :pdf_errors, [[:failed, 0]] => :pdf_failed, [[:no_profile, 0]] => :pdf_no_profile, [] => :no_pdf,
    [[:no_profile, 0], [:ok, 2]] => :pdf_errors
  }.each do |pairs, reason|
    it "stands in with the crawl of a passed provider: #{reason}" do
      readings = pairs.each_with_index.map { |(status, errors), index| reading(status, errors:, name: "p#{index}.pdf") }
      expect(choose(readings)).to have_attributes(source: :crawl, reason:)
      expect(choose(readings)).to be_crawl
      expect(choose(readings).results_path).to eq('/d/results.new/262/ficr-lt4.json')
    end
  end

  it 'offers the crawl of a provider that did not pass, without choosing it' do
    allow(DataFix::CrawlParity).to receive(:passed?).and_return(false)
    expect(choose([reading(:no_profile)])).to have_attributes(source: :none, reason: :crawl_unverified)
  end

  it 'gives its Phase 1 record (file names only)' do
    expect(choose([reading(:failed)]).to_meta)
      .to eq('source' => 'crawl', 'reason' => 'pdf_failed', 'pdf' => 'meet-res.pdf', 'crawl' => 'ficr-lt4.json', 'provider' => 'ficr')
  end
end
