# frozen_string_literal: true

require 'rails_helper'

# 0.20.31: the source rule of one Data-Fix source (Phase 1 '_meta.source_choice', the Step 1 card, the prepare job).
RSpec.describe DataFix::SourceChoiceLookup do
  let(:root) { Dir.mktmpdir('source-choice-lookup-') }
  let(:season_dir) { File.join(root, 'results.new', '262').tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:fin_url) { 'https://www.federnuoto.it/x.html#/risultati/150091:a.html' }

  after(:each) { FileUtils.rm_rf(root) }

  def write!(name, hash) = File.join(season_dir, name).tap { |path| File.write(path, JSON.generate(hash)) }

  def crawl!(fin_event_id: '150091', url: 'https://nuoto.ficr.it/#/NUO/x')
    meta = fin_event_id ? { '_meta' => { 'fin_event_id' => fin_event_id } } : {}
    write!('ficr-lt4.json', meta.merge('layoutType' => 4, 'meetingURL' => url, 'events' => []))
  end

  # A result PDF of the FIN event 150091 (read well, its LT4 written; status nil: not read yet).
  def pdf!(status: :ok)
    dir = File.join(root, 'pdfs', '262').tap { |path| FileUtils.mkdir_p(path) }
    pdf = File.join(dir, 'm-res.pdf').tap { |path| File.write(path, '') }
    File.write(File.join(dir, 'downloads.json'), JSON.generate('version' => 1, 'files' => { 'm-res.pdf' => { 'meetingURL' => fin_url } }))
    lt4 = File.join(season_dir, 'm-res-lt4.json')
    return lt4 unless status # (an LT4 on disk counts as a reading: none before the extraction)

    write!('m-res-lt4.json', 'layoutType' => 4, 'meetingURL' => fin_url, 'events' => [], '_meta' => { 'source' => 'pdf_profile' })

    PdfResults::ScanState.start!(File.realpath(pdf), {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(File.realpath(pdf), PdfResults::Extraction::Result.new(status:, message: 'm', lt4_path: nil,
                                                                                                    profile_id: 'fin', report: { 'errors' => 0 }))
    lt4
  end

  def lookup(path) = described_class.call(path)&.then { |choice| [choice.source, choice.reason] }

  it 'weighs a linked provider crawl against the result PDFs of its FIN event' do
    path = crawl!
    expect(lookup(path)).to eq(%i[crawl no_pdf])
    pdf!(status: nil)
    expect(lookup(path)).to eq(%i[none pdf_unread])
    pdf!
    expect(lookup(path)).to eq(%i[pdf pdf_ok])
  end

  it 'weighs the LT4 of a result PDF against a linked crawl of the same folder' do
    lt4 = pdf!
    expect(lookup(lt4)).to be_nil
    crawl!
    expect(lookup(lt4)).to eq(%i[pdf pdf_ok])
  end

  it 'covers no source of a row that also has a FIN results crawl (the board prepares that one instead)', :aggregate_failures do
    path = crawl!
    lt4 = pdf!
    write!('2026-11-08-m.json', 'layoutType' => 2, 'meetingURL' => fin_url,
                                'sections' => [{ 'title' => '50 SL', 'rows' => [{ 'name' => 'X', 'timing' => '30.00' }] }])
    expect(lookup(path)).to be_nil
    expect(lookup(lt4)).to be_nil
  end

  # (0.20.39 final review) the card follows the board: the LT4 of a PDF with no reading of the row (an alias copy
  # extracted by hand) is a results source the board counts as a FIN results crawl (SeasonBoard::SourceChoices), so
  # neither takes the rule
  it 'covers no source of a row whose folder holds the LT4 of a PDF the row does not read, as the board', :aggregate_failures do
    path = write!('ficr-lt4.json', '_meta' => { 'fin_event_id' => '150091' }, 'layoutType' => 4, 'meetingURL' => 'https://nuoto.ficr.it/#/NUO/x',
                                   'events' => [{ 'eventCode' => '50SL', 'results' => [{ 'timing' => '30.00' }] }])
    lt4 = pdf!
    write!('m-res-copy-lt4.json', 'layoutType' => 4, 'meetingURL' => fin_url, '_meta' => { 'source' => 'pdf_profile' },
                                  'events' => [{ 'eventCode' => '50SL', 'results' => [{ 'timing' => '30.00' }] }])
    board = SeasonBoard::SourceChoices.new(season_id: 262, data_dir: root).apply!(SeasonBoard::DiskIndex.new(season_id: 262, data_dir: root).for('150091'))

    expect(board.source_choice).to be_nil
    expect([lookup(path), lookup(lt4)]).to eq([nil, nil])
  end

  it 'still covers the crawl next to a result-free FIN crawl (a meeting crawled before its results), a phase file or a backup' do
    path = crawl!
    write!('2026-11-08-m.json', 'layoutType' => 2, 'meetingURL' => fin_url, 'sections' => [], '_meta' => { 'meeting_only' => true })
    write!('2026-11-08-other-lt4-phase1.json', 'layoutType' => 4, 'meetingURL' => fin_url, 'events' => [{ 'results' => [{ 'timing' => '30.00' }] }])
    expect(lookup(path)).to eq(%i[crawl no_pdf])
  end

  it 'covers neither an unlinked crawl, a FIN crawl nor a missing file (never raises)' do
    expect(lookup(crawl!(fin_event_id: nil))).to be_nil
    expect(lookup(write!('m.json', 'layoutType' => 2, 'meetingURL' => fin_url))).to be_nil
    expect(lookup(File.join(season_dir, 'none-lt4.json'))).to be_nil
    expect(lookup(nil)).to be_nil
  end
end
