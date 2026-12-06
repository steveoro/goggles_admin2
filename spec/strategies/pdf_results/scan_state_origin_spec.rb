# frozen_string_literal: true

require 'rails_helper'

# P11b: the additive keys of the PDF state used by the automatic extraction ('origin', 'file', 'refused').
RSpec.describe PdfResults::ScanState do
  let(:dir) { Dir.mktmpdir('scan-state-origin-') }
  let(:pdf) { File.join(dir, 'pdfs', '242', 'sample-res.pdf') }
  let(:extraction) { PdfResults::Extraction::Result.new(status: :no_profile, message: 'none', lt4_path: nil, profile_id: nil, report: nil) }

  def read = described_class.read(pdf)

  before(:each) do
    FileUtils.mkdir_p(File.dirname(pdf))
    File.write(pdf, '%PDF-1.4')
  end

  after(:each) { FileUtils.rm_rf(dir) }

  it "reads an operator state (no 'origin', 'file' or 'refused' key) as before" do
    described_class.queue!(pdf, {}, engine: 'profile')
    expect(read.payload.keys).not_to include('origin', 'file', 'refused')
    expect(read).to have_attributes(origin: 'operator', auto?: false, file: nil, refused: nil, refused?: false)
  end

  it 'keeps the automatic origin from queue! to the outcome, and records the file signature at the start' do
    described_class.queue!(pdf, {}, engine: 'profile', origin: 'auto')
    expect(read).to have_attributes(origin: 'auto', auto?: true)
    described_class.start!(pdf, {})
    expect(read).to have_attributes(running?: true, engine: 'profile', origin: 'auto', file: { 'size' => 8, 'mtime' => File.mtime(pdf).to_i })
    described_class.finish_extraction!(pdf, extraction)
    expect(read).to have_attributes(done?: true, outcome: 'no_profile', origin: 'auto', file: described_class.file_signature(pdf))
  end

  it 'answers the signature of a file (size and mtime), nil for a missing one' do
    expect(described_class.file_signature(pdf)).to eq('size' => 8, 'mtime' => File.mtime(pdf).to_i)
    expect(described_class.file_signature(File.join(dir, 'missing.pdf'))).to be_nil
  end

  it 'marks a run that never started as refused: failed, profile engine, the reason and message kept, not pending' do
    described_class.queue!(pdf, {}, engine: 'profile', origin: 'auto')
    described_class.refuse!(pdf, 'automation_paused', 'automation paused')
    expect(read).to have_attributes(failed?: true, pending?: false, extraction?: true, refused: 'automation_paused', refused?: true,
                                    error: 'automation paused', origin: 'auto', outcome: nil)
  end

  it 'drops the refusal when the PDF is queued again' do
    described_class.refuse!(pdf, 'db_restore', 'restore')
    described_class.queue!(pdf, {}, engine: 'profile')
    expect(read).to have_attributes(refused?: false, origin: 'operator')
  end
end
