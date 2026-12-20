# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# 'pdf_results:compare_db pdf=': a PDF archived in 'pdfs.done/<season>/' is extracted with its season, into a temporary
# folder. The extraction is stubbed (a real one would need a PDF under crawler/data).
RSpec.describe 'pdf_results:compare_db' do # rubocop:disable RSpec/DescribeClass
  let(:task) { Rake::Task['pdf_results:compare_db'] }
  let(:failed) do
    PdfResults::Extraction::Result.new(status: :failed, message: 'stubbed', lt4_path: nil, profile_id: nil, report: nil)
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

  before(:each) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('pdf_results:compare_db')
    allow(PdfResults::Extraction).to receive(:call).and_return(failed)
  end

  it 'extracts an archived PDF with the season of its pdfs.done folder, into a temporary folder' do
    pdf = Rails.root.join('crawler/data/pdfs.done/262/2026-11-22-Some_Meeting-res.pdf').to_s
    status = nil
    expect { status = run_task(pdf:, meeting_id: 1).last }.to output(a_string_including('Extraction failed: stubbed')).to_stderr
    expect(status).to eq(1)
    expect(PdfResults::Extraction).to have_received(:call)
      .with(pdf_path: pdf, output_dir: a_string_including('pdf_compare_db'), season_id: 262)
  end

  it 'passes the season of a PDF of pdfs/<season> too' do
    pdf = Rails.root.join('crawler/data/pdfs/252/2026-01-31-Other-res.pdf').to_s
    expect { run_task(pdf:, meeting_id: 1) }.to output.to_stderr
    expect(PdfResults::Extraction).to have_received(:call).with(hash_including(season_id: 252))
  end

  it 'refuses limit=-1 and an out= file in a missing folder before any extraction', :aggregate_failures do
    pdf = Rails.root.join('crawler/data/pdfs/252/2026-01-31-Other-res.pdf').to_s
    [{ limit: '-1' }, { out: Rails.root.join('tmp/no-such-folder-x/report.json').to_s }].each do |args|
      status = nil
      expect { status = run_task(pdf:, meeting_id: 1, **args).last }.to output(a_string_including('Usage: pdf_results:compare_db')).to_stderr
      expect(status).to eq(1)
    end
    expect(PdfResults::Extraction).not_to have_received(:call)
  end
end
