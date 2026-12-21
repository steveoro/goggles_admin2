# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# The words come from the TSV fixtures (Geometry::WordSource stubbed: no pdftotext); every file lives in a temporary
# data root, never in crawler/data.
RSpec.describe PdfResults::Extraction, type: :strategy do
  let(:data_root) { Dir.mktmpdir('pdf-extraction-spec-') }
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }
  let(:pdf_name) { '2025-03-15-ZZ_Trofeo_di_Prova-res.pdf' }
  let(:pdf_path) { write_pdf(pdf_name) }
  let(:out_path) { File.join(data_root, 'results.new/242/2025-03-15-ZZ_Trofeo_di_Prova-res-lt4.json') }
  let(:fixture_pages) { %w[calvino_p1] }

  before(:each) do
    allow(PdfResults::Geometry::WordSource).to receive(:call) do |_path, **_range|
      fixture_pages.flat_map { |name| PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join("#{name}.tsv"))) }
    end
  end

  after(:each) { FileUtils.rm_rf(data_root) }

  def write_pdf(name, season: '242', folder: 'pdfs')
    path = File.join(data_root, folder, season, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "%PDF-1.4 fake #{name}")
    path
  end

  def extract(**options)
    described_class.call(pdf_path:, data_root:, **options)
  end

  def written
    JSON.parse(File.read(out_path))
  end

  describe 'a PDF with a matching profile' do
    subject(:result) { extract }

    it "writes '<pdf base>-lt4.json' in results.new/<season> and reports it", :aggregate_failures do
      expect(result).to have_attributes(status: :ok, profile_id: 'fin', lt4_path: out_path)
      expect(result.message).to match(/\Aextracted: 1 events, 24 results/)
      expect(result.report).to include('profile' => 'fin', 'pdf_sha256' => Digest::SHA256.file(pdf_path).hexdigest, 'lt4_path' => out_path,
                                       'events' => 1, 'results' => 24, 'ok' => true)
      expect(written).to include('layoutType' => 4, 'seasonId' => 242)
      expect(written['events'].sum { |event| event['results'].size }).to eq(24)
      expect(written['_meta']).to include('source' => 'pdf_profile', 'profile' => 'fin', 'pdf_sha256' => Digest::SHA256.file(pdf_path).hexdigest)
      expect(Dir.children(File.dirname(out_path))).to eq([File.basename(out_path)]) # (no temp file left)
    end

    it 'takes the meeting date from the PDF file name when neither the link nor the PDF gives one' do
      expect(result).to be_ok
      expect(written['dates']).to eq('2025-03-15')
    end

    it 'takes the header from the crawled meeting JSON of the same base name' do
      crawled = File.join(data_root, 'results.done/242/2025-03-15-ZZ_Trofeo_di_Prova.json')
      FileUtils.mkdir_p(File.dirname(crawled))
      File.write(crawled, JSON.generate('layoutType' => 4, 'meetingName' => 'ZZ Trofeo Ufficiale', 'dates' => '2025-03-16',
                                        'meetingURL' => 'https://www.federnuoto.it/x.html#/risultati/150001:zz.html'))
      expect(result).to be_ok
      expect(written).to include('meetingName' => 'ZZ Trofeo Ufficiale', 'dates' => '2025-03-16',
                                 'meetingURL' => 'https://www.federnuoto.it/x.html#/risultati/150001:zz.html')
    end

    it 'passes the page range to the word source' do
      expect(extract(pages: '2-3')).to be_ok
      expect(PdfResults::Geometry::WordSource).to have_received(:call).with(File.realpath(pdf_path), first_page: 2, last_page: 3)
    end

    it 'writes into output_dir when given (and nowhere else)' do
      other = File.join(data_root, 'elsewhere')
      outcome = extract(output_dir: other)
      expect(outcome.lt4_path).to eq(File.join(other, '2025-03-15-ZZ_Trofeo_di_Prova-res-lt4.json'))
      expect(File).to exist(outcome.lt4_path)
      expect(File).not_to exist(out_path)
    end
  end

  describe 'a forced profile' do
    it 'reads every page with it, and fails on an unknown id' do
      expect(extract(profile: 'fin')).to have_attributes(status: :ok, profile_id: 'fin')
      expect(extract(profile: 'zz_unknown', force: true)).to have_attributes(status: :failed, message: "unknown profile 'zz_unknown'")
    end
  end

  describe 'no matching profile' do
    let(:fixture_pages) { %w[nomatch_p1] }

    it 'writes nothing and says so' do
      expect(extract).to have_attributes(status: :no_profile, profile_id: nil, report: nil)
      expect(File).not_to exist(out_path)
    end
  end

  describe 'an existing output' do
    def write_existing(meta)
      FileUtils.mkdir_p(File.dirname(out_path))
      File.write(out_path, JSON.generate('layoutType' => 4, 'events' => [], '_meta' => meta))
    end

    it 'is never replaced without force' do
      write_existing('source' => 'pdf_profile')
      expect(extract).to have_attributes(status: :exists, lt4_path: out_path)
      expect(written['events']).to eq([])
    end

    it 'is backed up as .orig, then replaced, with force (an output of this extraction only)', :aggregate_failures do
      write_existing('source' => 'pdf_profile')
      first = extract(force: true)
      expect(first).to have_attributes(status: :ok, message: a_string_ending_with('backed up as 2025-03-15-ZZ_Trofeo_di_Prova-res-lt4.orig.json'))
      expect(JSON.parse(File.read(out_path.sub('-lt4.json', '-lt4.orig.json')))['events']).to eq([])
      expect(written['events'].size).to eq(2) # (a 'Master Mixed' event: one per gender)

      expect(extract(force: true)).to be_ok
      expect(File).to exist(out_path.sub('-lt4.json', '-lt4.orig-2.json'))
    end

    it 'names the backup of the replaced output on the result (nil when nothing was replaced)' do
      expect(extract(force: true).backup_path).to be_nil
      expect(extract(force: true).backup_path).to eq(out_path.sub('-lt4.json', '-lt4.orig.json'))
    end

    it 'is never replaced, even with force, when this extraction did not write it' do
      write_existing('source' => 'crawler')
      outcome = extract(force: true)
      expect(outcome).to have_attributes(status: :exists, message: a_string_including('not written by this extraction'))
      expect(written['_meta']).to eq('source' => 'crawler')
      File.write(out_path, '{ broken')
      expect(extract(force: true).status).to eq(:exists)
    end
  end

  describe 'an archived PDF (pdfs.done/<season>, read by pdf_results:regress and compare_db)' do
    let(:archived) { write_pdf(pdf_name, folder: 'pdfs.done', season: '262') }
    let(:out_dir) { Dir.mktmpdir('pdf-extraction-spec-out-') }

    after(:each) { FileUtils.rm_rf(out_dir) }

    it 'is refused without season_id, as before' do
      expect(described_class.call(pdf_path: archived, data_root:))
        .to have_attributes(status: :failed, message: a_string_including('cannot detect the season'))
    end

    it 'is refused with season_id: but no output_dir:, writing nothing (no LT4 of an archived PDF in results.new)', :aggregate_failures do
      result = described_class.call(pdf_path: archived, data_root:, season_id: 262)
      expect(result).to have_attributes(status: :failed, message: a_string_including('season_id', 'output_dir'))
      expect(Dir.exist?(File.join(data_root, 'results.new'))).to be(false)
    end

    # (0.20.45) the 300-character cut fell inside the PDF path, at another place for pdfs/ and pdfs.done/
    it 'keeps a long failure message whole, so pdf_results:regress sees the same failure in both folders', :aggregate_failures do
      allow(PdfResults::Geometry::WordSource).to receive(:call) { |path, **| raise StandardError, "#{'x' * 280} reading #{path}" }
      working = described_class.call(pdf_path:, data_root:)
      archived_copy = described_class.call(pdf_path: write_pdf(pdf_name, folder: 'pdfs.done', season: '242'), data_root:, season_id: 242,
                                           output_dir: out_dir)
      expect(working.message).to end_with(pdf_path)
      expect(PdfResults::Regress::Summary.call(working, data_root:)).to eq(PdfResults::Regress::Summary.call(archived_copy, data_root:))
    end

    it 'is read with season_id: into the output_dir only', :aggregate_failures do
      result = described_class.call(pdf_path: archived, data_root:, season_id: 262, output_dir: out_dir)
      expect(result.status).to eq(:ok)
      expect(result.lt4_path).to eq(File.join(out_dir, "#{File.basename(pdf_name, '.pdf')}-lt4.json"))
      expect(JSON.parse(File.read(result.lt4_path))['seasonId']).to eq(262)
      expect(Dir.exist?(File.join(data_root, 'results.new'))).to be(false)
    end
  end

  describe 'PdfResults::ExtractionPaths (the naming convention of the output)' do
    let(:paths) { PdfResults::ExtractionPaths }

    it 'maps a PDF of pdfs/<season> to its output and back' do
      lt4 = paths.lt4_path_for(pdf_path)
      expect(lt4.to_s).to eq(out_path)
      expect(paths.pdf_path_for(lt4).to_s).to eq(pdf_path)
      expect(paths.pdf_path_for(out_path).to_s).to eq(pdf_path)
    end

    it 'gives the path of a PDF still missing, and the .PDF spelling when only that one exists' do
      missing = File.join(data_root, 'results.new/242/2025-01-01-Nothing-res-lt4.json')
      expect(paths.pdf_path_for(missing).to_s).to eq(File.join(data_root, 'pdfs/242/2025-01-01-Nothing-res.pdf'))
      upper = write_pdf('2025-01-02-Upper-res.PDF')
      expect(paths.pdf_path_for(File.join(data_root, 'results.new/242/2025-01-02-Upper-res-lt4.json')).to_s).to eq(upper)
    end

    it 'reads the season of a PDF in pdfs/<season> or pdfs.done/<season>' do
      expect(paths.pdf_season_id('/x/pdfs/242/a-res.pdf')).to eq(242)
      expect(paths.pdf_season_id('/x/pdfs.done/262/a-res.pdf')).to eq(262)
      expect(paths.pdf_season_id('/x/results.done/262/a.json')).to be_nil
      expect(paths.pdf_season_id('/x/pdfs.done/misc/a.pdf')).to be_nil
      expect(paths.pdf_season_id('/x/a.pdf')).to be_nil
    end

    it 'gives nil for a path outside the convention' do
      expect(paths.lt4_path_for(File.join(data_root, 'misc/x.pdf'))).to be_nil
      expect(paths.lt4_path_for(File.join(data_root, 'pdfs/abc/x.pdf'))).to be_nil
      expect(paths.pdf_path_for(File.join(data_root, 'results.new/242/x.json'))).to be_nil
      expect(paths.pdf_path_for(File.join(data_root, 'results.new/242/-lt4.json'))).to be_nil
      expect(paths.pdf_path_for(File.join(data_root, 'results.done/242/x-lt4.json'))).to be_nil
      expect(paths.pdf_path_for(File.join(data_root, 'results.new/misc/x-lt4.json'))).to be_nil
    end
  end

  describe 'refusals (never raises)' do
    it 'fails for a PDF outside the data root, a missing one and one outside pdfs/<season>/' do
      outside = Tempfile.create(['zz-outside', '.pdf'])
      expect(described_class.call(pdf_path: outside.path, data_root:)).to have_attributes(status: :failed, message: a_string_including('outside'))
      expect(described_class.call(pdf_path: File.join(data_root, 'pdfs/242/missing.pdf'), data_root:).status).to eq(:failed)
      loose = File.join(data_root, 'misc/2025-03-15-x-res.pdf')
      FileUtils.mkdir_p(File.dirname(loose))
      File.binwrite(loose, '%PDF')
      expect(described_class.call(pdf_path: loose, data_root:)).to have_attributes(status: :failed, message: a_string_including('season'))
    ensure
      outside&.close
      FileUtils.rm_f(outside&.path)
    end

    it 'fails on an invalid page range and on a word source error' do
      expect(extract(pages: 'two').status).to eq(:failed)
      allow(PdfResults::Geometry::WordSource).to receive(:call).and_raise(PdfResults::Geometry::WordSource::Error, 'pdftotext failed')
      expect(extract).to have_attributes(status: :failed, message: 'pdftotext failed')
      expect(File).not_to exist(out_path)
    end
  end
end
