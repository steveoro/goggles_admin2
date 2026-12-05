# frozen_string_literal: true

require 'rails_helper'
require_relative '../summary_fixtures'

RSpec.describe Inbox::Sources::PdfNeedsProfile do
  include InboxSummaryFixtures

  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  let(:data_dir) { Pathname.new(Dir.mktmpdir('inbox-pdf-')).realpath }
  let(:pdf) { data_dir.join('pdfs/262/Lazio-res.pdf') }
  let(:context) { inbox_context(data_dir:) }

  def extraction_result(status) = PdfResults::Extraction::Result.new(status:, message: 'm', lt4_path: nil, profile_id: nil, report: nil)

  def finish(path, status)
    PdfResults::ScanState.queue!(path, {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(path, extraction_result(status))
  end

  before(:each) do
    FileUtils.mkdir_p(pdf.dirname)
    File.write(pdf, '%PDF')
  end

  after(:each) { FileUtils.rm_rf(data_dir) }

  it 'is registered in the inbox registry' do
    expect(Inbox::Registry.sources).to include(described_class)
  end

  it 'emits one item per PDF whose last extraction ended in no_profile, opening the PDF page' do
    finish(pdf, :no_profile)
    item = described_class.new.items(context).sole
    expect(item).to have_attributes(key: 'pdf:262:Lazio-res.pdf:needs_profile', kind: :pdf_needs_profile, band: :review,
                                    subject: hash_including(file_path: pdf.to_s, season_id: 262))
    expect(item.title).to eq('Lazio-res.pdf: no layout profile matches this PDF')
    expect(item.action).to have_attributes(label: 'Open the PDF', http_method: :get, path: '/sources/pdfs/show?path=pdfs%2F262%2FLazio-res.pdf')
    expect(item.secondary_action).to have_attributes(label: 'Draft a profile', http_method: :get, path: '/sources/pdfs/profile?path=pdfs%2F262%2FLazio-res.pdf')
  end

  it 'emits nothing for a successful extraction, a legacy scan, a failure, or once the PDF is gone' do
    finish(pdf, :ok)
    expect(described_class.new.items(context)).to be_empty
    finish(pdf, :failed)
    expect(described_class.new.items(context)).to be_empty
    PdfResults::ScanState.queue!(pdf)
    expect(described_class.new.items(context)).to be_empty
    finish(pdf, :no_profile)
    FileUtils.rm_f(pdf)
    expect(described_class.new.items(context)).to be_empty
  end

  it 'goes away when a later extraction succeeds' do
    finish(pdf, :no_profile)
    expect(described_class.new.items(context).size).to eq(1)
    finish(pdf, :ok)
    expect(described_class.new.items(context)).to be_empty
  end
end
