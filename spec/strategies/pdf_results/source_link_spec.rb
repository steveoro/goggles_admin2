# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe PdfResults::SourceLink, type: :strategy do
  let(:base_dir) { Pathname.new(Dir.mktmpdir('source-link-spec-')).realpath }
  let(:data_root) { base_dir.join('data') }
  let(:pdf_name) { '2025-03-15-Trofeo_di_Prova-res.pdf' }
  let(:pdf_path) { write_file("pdfs/242/#{pdf_name}", '%PDF-1.4') }
  let(:lt2_meeting) do
    {
      'layoutType' => 2, 'name' => '1° Trofeo di Prova', 'meetingURL' => 'https://fin.example/meeting/1',
      'manifestURL' => 'https://fin.example/manifest/1.pdf', 'resultsPdfURL' => 'https://fin.example/results/1.pdf',
      'dateDay1' => '15', 'dateMonth1' => 'Marzo', 'dateYear1' => '2025', 'dateDay2' => '16', 'dateMonth2' => 'Marzo', 'dateYear2' => '2025',
      'venue1' => 'Piscina Comunale', 'address1' => 'Via Roma 1, Nowhere', 'poolLength' => '25'
    }
  end

  after(:each) { FileUtils.rm_rf(base_dir) }

  def write_file(relative, content)
    path = data_root.join(relative)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, content.is_a?(String) ? content : JSON.generate(content))
    path
  end

  def ledger(files)
    write_file('pdfs/242/downloads.json', { 'version' => 1, 'files' => files })
  end

  def link
    described_class.call(pdf_path:, data_root:)
  end

  it 'returns an empty Hash when nothing is known about the PDF' do
    expect(link).to eq({})
  end

  it 'refuses a PDF outside the data root' do
    outside = base_dir.join('elsewhere.pdf').tap { |path| File.write(path, '%PDF') }
    expect(described_class.call(pdf_path: outside, data_root:)).to eq({})
  end

  context 'with a ledger entry' do
    it 'reads the URLs and the meeting name of the entry (blank values left out)' do
      ledger(pdf_name => { 'sha256' => 'x', 'url' => 'https://fin.example/results/1.pdf', 'meetingURL' => 'https://fin.example/meeting/1',
                           'meetingName' => nil, 'aliases' => [] })
      expect(link).to eq('resultsPdfURL' => 'https://fin.example/results/1.pdf', 'meetingURL' => 'https://fin.example/meeting/1')
    end

    it 'finds the entry by alias' do
      ledger('2025-03-15-Trofeo_di_Prova_bis-res.pdf' => { 'url' => 'https://fin.example/r.pdf', 'meetingName' => 'Trofeo', 'aliases' => [pdf_name] })
      expect(link).to eq('resultsPdfURL' => 'https://fin.example/r.pdf', 'meetingName' => 'Trofeo')
    end

    it 'ignores an unreadable ledger' do
      write_file('pdfs/242/downloads.json', '{ not json')
      expect(link).to eq({})
    end
  end

  context 'with the crawled meeting JSON' do
    it 'maps the layout 2 header of results.new' do
      write_file('results.new/242/2025-03-15-Trofeo_di_Prova.json', lt2_meeting)
      expect(link).to eq(
        'meetingName' => '1° Trofeo di Prova', 'meetingURL' => 'https://fin.example/meeting/1', 'manifestURL' => 'https://fin.example/manifest/1.pdf',
        'resultsPdfURL' => 'https://fin.example/results/1.pdf', 'dates' => '2025-03-15,2025-03-16', 'place' => 'Piscina Comunale',
        'venueName' => 'Piscina Comunale', 'venueAddress' => 'Via Roma 1, Nowhere', 'poolLength' => '25'
      )
    end

    it 'prefers results.new to results.done, and results.done to the newest backup' do
      write_file('results.backup/242/cleanup-20250101-000000/2025-03-15-Trofeo_di_Prova.json', lt2_meeting.merge('name' => 'Old backup'))
      write_file('results.backup/242/cleanup-20250301-000000/2025-03-15-Trofeo_di_Prova.json', lt2_meeting.merge('name' => 'New backup'))
      expect(link['meetingName']).to eq('New backup')

      write_file('results.done/242/2025-03-15-Trofeo_di_Prova.json', lt2_meeting.merge('name' => 'Done'))
      expect(link['meetingName']).to eq('Done')

      write_file('results.new/242/2025-03-15-Trofeo_di_Prova.json', lt2_meeting.merge('name' => 'New'))
      expect(link['meetingName']).to eq('New')
    end

    it 'reads a layout 4 file and the base names of the ledger entry' do
      ledger('2025-03-15-Trofeo-res.pdf' => { 'url' => 'https://fin.example/r.pdf', 'aliases' => [pdf_name] })
      write_file('results.done/242/2025-03-15-Trofeo.json', { 'layoutType' => 4, 'meetingName' => 'Trofeo LT4', 'dates' => '2025-03-15', 'place' => 'Nowhere' })
      expect(link).to eq('resultsPdfURL' => 'https://fin.example/r.pdf', 'meetingName' => 'Trofeo LT4', 'dates' => '2025-03-15', 'place' => 'Nowhere')
    end

    it 'lets the ledger win over the crawled values' do
      ledger(pdf_name => { 'url' => 'https://fin.example/ledger.pdf', 'meetingName' => 'Ledger name' })
      write_file('results.new/242/2025-03-15-Trofeo_di_Prova.json', lt2_meeting)
      expect(link).to include('resultsPdfURL' => 'https://fin.example/ledger.pdf', 'meetingName' => 'Ledger name', 'dates' => '2025-03-15,2025-03-16')
    end

    it 'skips invalid dates and numeric months' do
      write_file('results.new/242/2025-03-15-Trofeo_di_Prova.json',
                 lt2_meeting.merge('dateMonth1' => '3', 'dateDay2' => '31', 'dateMonth2' => 'Febbraio'))
      expect(link['dates']).to eq('2025-03-15')
    end
  end
end
