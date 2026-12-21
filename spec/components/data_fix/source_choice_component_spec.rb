# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# 0.20.31: the Step 1 card of the source rule (DataFix::SourceChoice). Every file lives in a temporary data root.
RSpec.describe DataFix::SourceChoiceComponent, type: :component do
  let(:data_root) { Pathname.new(Dir.mktmpdir('source-choice-component-spec-')).realpath }
  let(:season_dir) { data_root.join('results.new/262').tap(&:mkpath) }
  let(:fin_url) { 'https://www.federnuoto.it/x.html#/risultati/150091:a.html' }
  let(:crawl_path) { season_dir.join('ficr-lt4.json').to_s }
  let(:pdf_lt4) { season_dir.join('m-res-lt4.json').to_s }

  after(:each) { FileUtils.rm_rf(data_root) }

  def crawl!(warnings: [], relays: [])
    events = [{ 'eventCode' => '4X50SL', 'relay' => true, 'results' => relays }]
    File.write(crawl_path, JSON.generate('_meta' => { 'fin_event_id' => '150091' }, 'layoutType' => 4, 'meetingURL' => 'https://nuoto.ficr.it/#/NUO/x',
                                         'events' => events, 'crawlerWarnings' => warnings))
  end

  # A result PDF of the FIN event (status nil: not read yet; :ok writes its LT4).
  def pdf!(status: :ok, errors: 0)
    dir = data_root.join('pdfs/262').tap(&:mkpath)
    pdf = dir.join('m-res.pdf').tap { |path| File.write(path, '%PDF') }
    File.write(dir.join('downloads.json'), JSON.generate('version' => 1, 'files' => { 'm-res.pdf' => { 'meetingURL' => fin_url } }))
    File.write(pdf_lt4, JSON.generate('layoutType' => 4, 'meetingURL' => fin_url, 'events' => [])) if status == :ok
    return unless status

    PdfResults::ScanState.start!(pdf.to_s, {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(pdf.to_s, PdfResults::Extraction::Result.new(status:, message: 'm', lt4_path: nil, profile_id: 'fin',
                                                                                          report: { 'errors' => errors }))
  end

  def render_for(source) = render_inline(described_class.new(source_path: source, data_root:))

  it 'says the crawl stands in and why, with its warnings and the relays it cannot stage' do
    crawl!(warnings: %w[w1 w2], relays: [{ 'team' => 'Rari Nantes', 'timing' => '2:01.00' }, { 'team' => 'Aquatica', 'category' => 'M120' }])
    pdf!(status: :no_profile)
    render_for(crawl_path)

    card = page.find('#data-fix-source-choice[data-source-choice="crawl"]')
    expect(card).to have_text(I18n.t('data_fix.source_choice.title.crawl', provider: 'FICR'))
    expect(card).to have_text(I18n.t('data_fix.source_choice.reasons.pdf_no_profile', pdf: 'm-res.pdf', provider: 'FICR'))
    expect(card).to have_css('li', text: 'w1')
    expect(card).to have_text(I18n.t('data_fix.source_choice.relays_without_category', count: 1))
    expect(card).to have_link(href: %r{/sources/pdfs\?path=pdfs%2F262%2Fm-res.pdf|/sources/pdfs/show\?path=})
  end

  it 'reads the crawl file once for its warnings and relays, again only when the file changes', :aggregate_failures do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    crawl!(warnings: %w[w1], relays: [{ 'team' => 'Rari Nantes' }])
    pdf!(status: :no_profile)
    allow(File).to receive(:read).and_call_original

    2.times { render_for(crawl_path) }
    expect(File).to have_received(:read).with(crawl_path).once

    crawl!(warnings: %w[w1 w3], relays: [{ 'team' => 'Rari Nantes' }])
    File.utime(Time.now, Time.now + 60, crawl_path) # rubocop:disable Rails/TimeZone
    render_for(crawl_path)
    expect(page).to have_css('li', text: 'w3')
    expect(File).to have_received(:read).with(crawl_path).twice
  end

  # (0.20.46) a code change that changes the facts bumps the version: the cached facts of an unchanged file are not served
  it 'reads the crawl file again when its facts version changes' do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    crawl!(warnings: %w[w1])
    pdf!(status: :no_profile)
    allow(File).to receive(:read).and_call_original

    render_for(crawl_path)
    stub_const("#{described_class}::CRAWL_FACTS_VERSION", described_class::CRAWL_FACTS_VERSION + 1)
    render_for(crawl_path)
    expect(File).to have_received(:read).with(crawl_path).twice
  end

  it "offers the board row's \"Switch to the PDF\" on the crawl when the rule chooses the PDF (crawl of the board's season)", :aggregate_failures do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(GogglesDb::Season.find(262))
    crawl!
    pdf!
    render_for(crawl_path)

    form = page.find("form[action='/season_board/handover']")
    expect(form).to have_css("input[name='fin_event_id'][value='150091']", visible: :hidden)
    expect(form).to have_button(I18n.t('season_board.actions.switch_to_pdf'))
    expect(form['data-turbo-confirm']).to eq(I18n.t('season_board.actions.switch_to_pdf_confirm'))

    render_for(pdf_lt4)
    expect(page).to have_no_css("form[action='/season_board/handover']")
  end

  # (0.20.39 final review) the handover switches only to a PDF whose error count is known (ResultsHandover#pdf_turned_good?)
  it 'offers no switch for a PDF chosen with an unknown error count' do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(GogglesDb::Season.find(262))
    crawl!
    pdf!(errors: nil)
    render_for(crawl_path)
    expect(page).to have_css('#data-fix-source-choice[data-source-choice="pdf"]')
    expect(page).to have_no_css("form[action='/season_board/handover']")
  end

  it 'offers no switch for a crawl of another season than the board one' do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(GogglesDb::Season.find(252))
    crawl!
    pdf!
    render_for(crawl_path)
    expect(page).to have_no_css("form[action='/season_board/handover']")
  end

  it 'asks to read the PDF first while it is not read' do
    crawl!
    pdf!(status: nil)
    render_for(crawl_path)
    expect(page).to have_css('#data-fix-source-choice.alert-warning[data-source-choice="none"]',
                             text: I18n.t('data_fix.source_choice.reasons.pdf_unread', pdf: 'm-res.pdf', provider: 'FICR'))
    expect(page).to have_css('#link-data-fix-source-choice-pdf')
  end

  it "on the crawl, points to the PDF's source once the PDF reads well; on the PDF's source, names the crawl kept as fallback" do
    crawl!
    pdf!
    render_for(crawl_path)
    expect(page).to have_css('#data-fix-source-choice.alert-warning[data-source-choice="pdf"]')
    expect(page).to have_link(id: 'link-data-fix-source-choice-other', href: /file_path=#{CGI.escape(pdf_lt4)}/)

    render_for(pdf_lt4)
    expect(page).to have_css('#data-fix-source-choice[data-source-choice="pdf"]', text: I18n.t('data_fix.source_choice.title.pdf_with_fallback', provider: 'FICR'))
  end

  it "on the PDF's source read with errors, points to the crawl that stands in" do
    crawl!
    pdf!(errors: 2)
    render_for(pdf_lt4)
    expect(page).to have_css('#data-fix-source-choice.alert-warning[data-source-choice="crawl"]')
    expect(page).to have_link(id: 'link-data-fix-source-choice-other', href: /file_path=#{CGI.escape(crawl_path)}/)
  end

  it 'renders nothing for a source the rule does not cover' do
    File.write(season_dir.join('m.json'), JSON.generate('layoutType' => 2, 'meetingURL' => fin_url))
    expect(render_for(season_dir.join('m.json').to_s).to_html).to be_blank
  end

  # 0.20.34 (W7): the PDF against the crawl, collapsed under the card, on both pages.
  it 'shows how far the PDF and the crawl are apart, when both exist' do
    crawl!
    pdf!
    summary = DataFix::CrawlComparisonSummary::Summary.new(rows: { pdf: 10, crawl: 11, paired: 9, only_pdf: 1, only_crawl: 2 },
                                                           different: { 'time' => 2 }, text: 'Rows table')
    allow(DataFix::CrawlComparisonSummary).to receive(:call).and_return(summary)
    [crawl_path, pdf_lt4].each do |source|
      details = render_for(source).at_css('details#data-fix-source-choice-comparison')
      expect(details.at_css('summary').text).to include('9', '1', '2', "#{I18n.t('data_fix.source_choice.comparison.fields.time')} 2")
      expect(details.at_css('pre').text).to eq('Rows table')
    end
    expect(DataFix::CrawlComparisonSummary).to have_received(:call).with(pdf_lt4_path: pdf_lt4, crawl_path:).twice
  end

  # (0.20.39 deferred, E3) the field names of the summary line follow the UI language
  it 'names the fields that differ in the language of the page' do
    crawl!
    pdf!
    summary = DataFix::CrawlComparisonSummary::Summary.new(rows: { pdf: 10, crawl: 11, paired: 9, only_pdf: 1, only_crawl: 2 },
                                                           different: { 'time' => 2, 'relay time' => 1, 'unknown' => 3 }, text: 'Rows table')
    allow(DataFix::CrawlComparisonSummary).to receive(:call).and_return(summary)
    text = I18n.with_locale(:it) { render_for(crawl_path).at_css('details#data-fix-source-choice-comparison summary').text }
    expect(text).to include('tempo 2', 'tempo staffetta 1', 'unknown 3')
  end

  it 'shows no comparison without the PDF LT4' do
    crawl!
    pdf!(status: nil)
    expect(render_for(crawl_path).at_css('details#data-fix-source-choice-comparison')).to be_nil
  end
end
