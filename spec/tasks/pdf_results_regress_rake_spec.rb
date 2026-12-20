# frozen_string_literal: true

require 'rails_helper'
require 'rake'
require 'tmpdir'

# 'pdf_results:regress': the runner reads fake PDFs of a temporary data root (Geometry::WordSource stubbed with a TSV
# fixture), the baseline lives in a temporary folder: nothing touches crawler/data nor tmp/pdf_regress.
RSpec.describe 'pdf_results:regress' do # rubocop:disable RSpec/DescribeClass
  let(:task) { Rake::Task['pdf_results:regress'] }
  let(:data_root) { Dir.mktmpdir('pdf-regress-rake-data-') }
  let(:baseline_root) { Dir.mktmpdir('pdf-regress-rake-baseline-') }
  let(:fixtures_dir) { Rails.root.join('spec/fixtures/pdf_results/tsv') }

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

  def write_pdf(relative)
    path = File.join(data_root, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, "%PDF-1.4 fake #{relative}")
  end

  before(:each) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('pdf_results:regress')
    allow(PdfResults::Geometry::WordSource).to receive(:call) do |_path, **_range|
      PdfResults::Geometry::WordSource.parse_tsv(File.read(fixtures_dir.join('calvino_p1.tsv')))
    end
    allow(PdfResults::Regress::Runner).to(receive(:new).and_wrap_original { |original, **args| original.call(**args, data_root:) })
    allow(PdfResults::Regress::Baseline).to(receive(:new).and_wrap_original { |original, **_args| original.call(root: baseline_root) })
    write_pdf('pdfs/242/2025-03-15-A-res.pdf')
    write_pdf('pdfs.done/242/2025-03-16-B-res.pdf')
  end

  after(:each) { FileUtils.rm_rf([data_root, baseline_root]) }

  it 'refuses a run without seasons' do
    status = nil
    expect { status = run_task.last }.to output(a_string_including('Usage: pdf_results:regress')).to_stderr
    expect(status).to eq(1)
  end

  it 'refuses save=1 with only=, so a partial run never replaces a baseline' do
    status = nil
    expect { status = run_task(seasons: '242', save: '1', only: 'A-res').last }.to output(a_string_including('Usage')).to_stderr
    expect(status).to eq(1)
    expect(Dir.children(baseline_root)).to be_empty
  end

  it 'refuses to compare a season without a baseline, before reading any PDF' do
    allow(PdfResults::Extraction).to receive(:call)
    status = nil
    expect { status = run_task(seasons: '242').last }.to output(a_string_including('No baseline for season 242')).to_stderr
    expect(status).to eq(1)
    expect(PdfResults::Extraction).not_to have_received(:call)
  end

  it 'saves a baseline, then compares unchanged code with 0 changed', :aggregate_failures do
    out, status = run_task(seasons: '242', save: '1')
    expect(status).to be_nil
    expect(out).to include('[1/2] 2025-03-15-A-res.pdf: ok fin', 'Baseline written:')
    expect(File).to exist(File.join(baseline_root, '242.json'))

    out, status = run_task(seasons: '242')
    expect(status).to be_nil
    expect(out).to include('Season 242: 2 PDFs - 2 unchanged, 0 changed, 0 new, 0 gone; not read: 0 no profile, 0 failed')
  end

  it 'compares only the PDFs named by only=, and shows a PDF gone since the baseline' do
    run_task(seasons: '242', save: '1')
    out, = run_task(seasons: '242', only: 'B-res')
    expect(out).to include('Season 242: 1 PDFs - 1 unchanged, 0 changed, 0 new, 0 gone; not read: 0 no profile, 0 failed')

    FileUtils.rm_f(File.join(data_root, 'pdfs/242/2025-03-15-A-res.pdf'))
    out, = run_task(seasons: '242')
    expect(out).to include('1 gone', '2025-03-15-A-res.pdf (gone)')
  end

  it 'refuses limit=-1 before reading any PDF' do
    allow(PdfResults::Extraction).to receive(:call)
    status = nil
    expect { status = run_task(seasons: '242', save: '1', limit: '-1').last }.to output(a_string_including('Usage: pdf_results:regress')).to_stderr
    expect(status).to eq(1)
    expect(PdfResults::Extraction).not_to have_received(:call)
  end

  it 'refuses a corrupt baseline before reading any PDF, naming its season', :aggregate_failures do
    allow(PdfResults::Extraction).to receive(:call)
    ['{"pdfs": ', '{"pdfs": null}', '{"pdfs": []}', '[]'].each do |content|
      File.write(File.join(baseline_root, '242.json'), content)
      status = nil
      expect { status = run_task(seasons: '242').last }.to output(a_string_including('Baseline of season 242 unreadable')).to_stderr
      expect(status).to eq(1)
    end
    expect(PdfResults::Extraction).not_to have_received(:call)
  end

  it 'keeps the baseline of a season with no PDF on save=1, and exits with 1', :aggregate_failures do
    good = File.join(baseline_root, '252.json')
    File.write(good, '{"pdfs":{"x.pdf":{"status":"ok"}}}')
    out = nil
    status = nil
    expect { out, status = run_task(seasons: '242,252', save: '1') }.to output(a_string_including('no PDF found for season 252')).to_stderr
    expect(status).to eq(1)
    expect(File.read(good)).to eq('{"pdfs":{"x.pdf":{"status":"ok"}}}')
    expect(out).to include('Baseline written:')
    expect(File).to exist(File.join(baseline_root, '242.json'))
  end

  it 'says no baseline was written, not kept, for a season with no PDF and no baseline' do
    expect { run_task(seasons: '252', save: '1') }.to output(a_string_including('no PDF found for season 252').and(a_string_matching(/\A(?!.*kept)/m))).to_stderr
    expect(Dir.children(baseline_root)).to be_empty
  end
end
