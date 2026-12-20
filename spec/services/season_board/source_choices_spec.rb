# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

# 0.20.39 (D5 M6): the source rule of the Season board, applied to DiskIndex entries for every reader of
# Entry#results_source (Builder, Sources Results tab, Health meetings check).
RSpec.describe SeasonBoard::SourceChoices do
  include SeasonBoardDiskFixtures

  let(:data_dir) { Dir.mktmpdir('season-board-source-choices') }
  let(:fin_id) { '150091' }
  let(:disk) { SeasonBoard::DiskIndex.new(season_id: 262, data_dir:) }
  let(:choices) { described_class.new(season_id: 262, data_dir:) }

  after(:each) { FileUtils.rm_rf(data_dir) }

  def crawl!
    write_json('results.new', 'ficr-lt4.json', { '_meta' => { 'fin_event_id' => fin_id } }.merge(lt4_hash(results: true))
      .merge('meetingURL' => 'https://nuoto.ficr.it/#/NUO/x'))
  end

  # A result PDF of the FIN event, read with +errors+ validation errors (its LT4 written).
  def pdf!(errors: 0)
    path = File.realpath(write_file('pdfs', 'm-res.pdf'))
    write_json('pdfs', 'downloads.json', { 'version' => 1, 'files' => { 'm-res.pdf' => { 'meetingURL' => results_url(fin_id) } } })
    write_json('results.new', 'm-res-lt4.json', lt4_hash(fin_id:, results: true))
    PdfResults::ScanState.start!(path, {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(path, PdfResults::Extraction::Result.new(status: :ok, message: 'm', lt4_path: nil, profile_id: 'fin',
                                                                                      report: { 'errors' => errors }))
  end

  def results_source_name(entry) = File.basename(entry.results_source.lt4_path.to_s)

  it "gives the entry the rule's results source: the crawl in place of a PDF read with errors, the PDF read well", :aggregate_failures do
    crawl!
    pdf!(errors: 3)
    entry = choices.apply!(disk.for(fin_id))
    expect([entry.source_choice.source, results_source_name(entry)]).to eq([:crawl, 'ficr-lt4.json'])

    pdf!(errors: 0)
    entry = described_class.new(season_id: 262, data_dir:).apply!(SeasonBoard::DiskIndex.new(season_id: 262, data_dir:).for(fin_id))
    expect([entry.source_choice.source, results_source_name(entry)]).to eq([:pdf, 'm-res-lt4.json'])
  end

  it 'leaves alone an entry without a linked crawl, one holding a FIN results crawl, and nil', :aggregate_failures do
    pdf!(errors: 3)
    expect(choices.apply!(disk.for(fin_id)).source_choice).to be_nil

    crawl!
    write_json('results.new', 'm.json', lt2_hash(fin_id:, results: true))
    expect(described_class.new(season_id: 262, data_dir:).apply!(SeasonBoard::DiskIndex.new(season_id: 262, data_dir:).for(fin_id)).source_choice)
      .to be_nil
    expect(choices.apply!(nil)).to be_nil
  end
end
