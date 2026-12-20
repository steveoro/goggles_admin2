# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

# 0.20.31: the readings of a season's result PDFs by FIN event id (DataFix::SourceChoice, docs/plans/crawl-fallback-plan.md
# Task 16).
RSpec.describe SeasonBoard::PdfReadings do
  include SeasonBoardDiskFixtures

  let(:data_dir) { Dir.mktmpdir('season-board-pdf-readings') }
  let(:ledger) { {} }

  after(:each) { FileUtils.rm_rf(data_dir) }

  def readings = described_class.new(season_id: 262, data_dir:)

  # A result PDF linked to +fin+ by the download ledger (nil: no ledger entry).
  def pdf!(name, fin: '150091', aliases: [])
    path = write_file('pdfs', name)
    ledger[name] = { 'url' => "https://example.org/#{name}", 'meetingURL' => results_url(fin), 'aliases' => aliases } if fin
    write_json('pdfs', 'downloads.json', { 'version' => 1, 'files' => ledger })
    File.realpath(path)
  end

  # A finished extraction of +path+ (outcome +status+, +errors+ validation errors in its report: nil for no report);
  # an ok one without +lt4+ writes its LT4 ('results.new/262/<base>-lt4.json'), none when +lt4+ is false.
  def extracted!(path, status: :ok, errors: 0, lt4: nil)
    if status == :ok && lt4.nil?
      lt4_file = PdfResults::ExtractionPaths.lt4_path_for(path)
      FileUtils.mkdir_p(lt4_file.dirname)
      File.write(lt4_file, '{}') unless lt4_file.exist?
    end
    lt4 = nil if lt4 == false
    report = errors && { 'errors' => errors, 'warnings' => 0 }
    PdfResults::ScanState.start!(path, {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(path, PdfResults::Extraction::Result.new(status:, message: 'm', lt4_path: lt4, profile_id: 'fin', report:))
  end

  def statuses(fin = '150091') = readings.for(fin).to_h { |reading| [File.basename(reading.pdf_path), [reading.status, reading.errors]] }

  it 'lists the PDFs of a FIN event found in the download ledger, without the aliases still on disk (never extracted)' do
    pdf!('a-res.pdf', aliases: ['a-res-copy.pdf'])
    write_file('pdfs', 'a-res-copy.pdf')
    pdf!('b-res.pdf', fin: '150092')
    expect(statuses.keys).to eq(['a-res.pdf'])
    expect(statuses('150092').keys).to eq(['b-res.pdf'])
    expect(readings.for('150999')).to eq([])
  end

  it 'finds the FIN event of a PDF missing from the ledger in the crawled meeting JSON of the same name' do
    write_file('pdfs', 'c-res.pdf')
    write_json('results.new', 'c.json', lt2_hash(fin_id: '150093'))
    expect(statuses('150093').keys).to eq(['c-res.pdf'])
  end

  it 'reads every outcome of an extraction' do
    { 'none' => nil, 'ok' => [:ok, 0], 'errors' => [:ok, 3], 'unknown' => [:ok, nil], 'noprof' => [:no_profile, 0], 'failed' => [:failed, 0] }
      .each do |name, (status, errors)|
        path = pdf!("#{name}-res.pdf")
        extracted!(path, status:, errors:) if status
      end
    expect(statuses).to eq('none-res.pdf' => [:unread, nil], 'ok-res.pdf' => [:ok, 0], 'errors-res.pdf' => [:ok, 3], 'unknown-res.pdf' => [:ok, nil],
                           'noprof-res.pdf' => [:no_profile, nil], 'failed-res.pdf' => [:failed, nil])
  end

  it 'takes an LT4 on disk without an extraction state (rake pdf_results:extract, an ops DB reset) for a reading of unknown errors' do
    pdf!('rake-res.pdf')
    write_json('results.new', 'rake-res-lt4.json', lt4_hash(fin_id: '150091', results: true))
    expect(statuses).to eq('rake-res.pdf' => [:ok, nil])
    expect(readings.for('150091').sole).to be_good
  end

  it 'takes a legacy scan for not read yet, even with the LT4 of an earlier extraction on disk (final review I1)' do
    path = pdf!('l-res.pdf')
    write_json('results.new', 'l-res-lt4.json', lt4_hash(fin_id: '150091', results: true))
    extracted!(path, errors: 3)
    PdfResults::ScanState.queue!(path, {})
    expect(statuses).to eq('l-res.pdf' => [:unread, nil])
  end

  it 'takes the outcome of a PDF replaced since its extraction (same name, other size or time) for not read yet (final review I2)' do
    path = pdf!('n-res.pdf')
    extracted!(path, status: :no_profile)
    File.write(path, 'a corrected copy of the PDF, longer than the first one')
    expect(statuses).to eq('n-res.pdf' => [:unread, nil])
  end

  it 'takes a queued, running, refused or legacy state for not read yet' do
    PdfResults::ScanState.queue!(pdf!('q-res.pdf'), {}, engine: 'profile')
    PdfResults::ScanState.start!(pdf!('r-res.pdf'), {}, engine: 'profile')
    PdfResults::ScanState.refuse!(pdf!('x-res.pdf'), 'automation_paused', 'paused')
    PdfResults::ScanState.queue!(pdf!('l-res.pdf'), {})
    expect(statuses.values.uniq).to eq([[:unread, nil]])
  end

  it 'takes a reading with errors by an older profile version for not read yet (the current profile may read it)' do
    path = pdf!('old-res.pdf')
    lt4 = write_json('results.new', 'old-res-lt4.json', lt4_hash(fin_id: '150091', results: true)
      .merge('_meta' => { 'source' => PdfResults::Lt4Writer::SOURCE, 'profile' => 'fin', 'profile_version' => 1 }))
    extracted!(path, errors: 2, lt4:)
    allow(PdfResults::ProfileStaleness).to receive(:current_version).with('fin').and_return(2)
    expect(statuses).to eq('old-res.pdf' => [:unread, nil])
    extracted!(path, errors: 0, lt4:)
    expect(statuses).to eq('old-res.pdf' => [:ok, 0])
  end

  it 'takes an ok reading whose LT4 is no longer on disk (moved or deleted) for not read yet' do
    path = pdf!('gone-res.pdf')
    extracted!(path, lt4: false)
    expect(statuses).to eq('gone-res.pdf' => [:unread, nil])
  end

  it 'gives the LT4 an ok reading wrote' do
    path = pdf!('a-res.pdf')
    extracted!(path)
    expect(readings.for('150091').first.lt4_path).to eq(File.join(File.realpath(data_dir), 'results.new', '262', 'a-res-lt4.json'))
  end

  it 'reads the extraction states of the requested FIN event only' do
    pdf!('a-res.pdf')
    other = pdf!('b-res.pdf', fin: '150092')
    allow(PdfResults::ScanState).to receive(:read).and_call_original
    readings.for('150091')
    expect(PdfResults::ScanState).not_to have_received(:read).with(other)
  end

  it 'reads nothing without a PDF folder' do
    expect(readings.for('150091')).to eq([])
  end
end
