# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# 'pdf_results:compare_crawl': a PDF is extracted with the season of its folder into a temporary folder (stubbed: a
# real one would need a PDF under crawler/data); an LT4 is read as it is.
RSpec.describe 'pdf_results:compare_crawl' do # rubocop:disable RSpec/DescribeClass
  let(:task) { Rake::Task['pdf_results:compare_crawl'] }
  let(:failed) do
    PdfResults::Extraction::Result.new(status: :failed, message: 'stubbed', lt4_path: nil, profile_id: nil, report: nil)
  end
  let(:dir) { Dir.mktmpdir('compare_crawl_spec') }
  let(:swimmer) { "M|#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name.upcase}|1980|TEAM A" }
  let(:lt4) do
    { 'events' => [{ 'eventCode' => '100SL', 'eventGender' => 'M', 'relay' => false,
                     'results' => [{ 'swimmer' => swimmer, 'team' => 'TEAM A', 'timing' => "1'00.00", 'ranking' => 1 }] }] }
  end

  # [stdout, exit status (nil when the task does not exit)] of one run.
  def run_task(**env)
    env.each { |key, value| ENV[key.to_s] = value.to_s }
    task.reenable
    capture = StringIO.new
    original = $stdout
    $stdout = capture
    status = nil
    begin
      task.invoke
    rescue SystemExit => e
      status = e.status
    end
    [capture.string, status]
  ensure
    $stdout = original
    env.each_key { |key| ENV.delete(key.to_s) }
  end

  def write(name, data) = File.join(dir, name).tap { |path| File.write(path, JSON.generate(data)) }

  before(:each) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('pdf_results:compare_crawl')
    allow(PdfResults::Extraction).to receive(:call).and_return(failed)
  end

  after(:each) { FileUtils.rm_rf(dir) }

  it 'extracts a PDF of pdfs.done/<season> with its season, into a temporary folder' do
    pdf = Rails.root.join('crawler/data/pdfs.done/262/2026-11-22-Some_Meeting-res.pdf').to_s
    status = nil
    expect { status = run_task(pdf:, crawl: write('crawl.json', lt4)).last }.to output(a_string_including('Extraction failed: stubbed')).to_stderr
    expect(status).to eq(1)
    expect(PdfResults::Extraction).to have_received(:call)
      .with(pdf_path: pdf, output_dir: a_string_including('pdf_compare_crawl'), season_id: 262)
  end

  it 'reads a PDF LT4 as it is and prints the comparison', :aggregate_failures do
    out = File.join(dir, 'report.json')
    output, status = run_task(pdf: write('pdf.json', lt4), crawl: write('crawl.json', lt4), out:)
    expect(status).to be_nil
    expect(output).to include('Individual results', 'Only in the PDF: 0', 'Only in the crawl: 0')
    expect(JSON.parse(File.read(out))).to include('rows', 'fields', 'differences', 'notes')
    expect(PdfResults::Extraction).not_to have_received(:call)
  end

  it 'exits with 1 and the usage when a file is missing' do
    status = nil
    expect { status = run_task(pdf: write('pdf.json', lt4), crawl: File.join(dir, 'none.json')).last }
      .to output(a_string_including('Usage: pdf_results:compare_crawl')).to_stderr
    expect(status).to eq(1)
  end

  it 'refuses limit=-1 and an out= file in a missing folder before any extraction', :aggregate_failures do
    pdf = Rails.root.join('crawler/data/pdfs/262/2026-11-22-Some_Meeting-res.pdf').to_s
    crawl = write('crawl.json', lt4)
    [{ limit: '-1' }, { out: File.join(dir, 'none', 'report.json') }].each do |args|
      status = nil
      expect { status = run_task(pdf:, crawl:, **args).last }.to output(a_string_including('Usage: pdf_results:compare_crawl')).to_stderr
      expect(status).to eq(1)
    end
    expect(PdfResults::Extraction).not_to have_received(:call)
  end

  it 'refuses a crawl file that holds no results (a manifest LT4, an LT2 file) before any extraction', :aggregate_failures do
    pdf = Rails.root.join('crawler/data/pdfs/262/2026-11-22-Some_Meeting-res.pdf').to_s
    manifest = write('manifest.json', 'events' => [{ 'eventCode' => '100SL', 'results' => [] }])
    lt2 = write('lt2.json', 'layoutType' => 2, 'sections' => [{ 'rows' => [{ 'name' => 'x' }] }])
    [manifest, lt2].each do |crawl|
      status = nil
      expect { status = run_task(pdf:, crawl:).last }.to output(a_string_including('holds no results')).to_stderr
      expect(status).to eq(1)
    end
    expect(PdfResults::Extraction).not_to have_received(:call)
  end
end
