# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

RSpec.describe SeasonBoard::SourceProbe do
  include SeasonBoardDiskFixtures

  subject(:probe) { described_class.new }

  let(:data_dir) { Dir.mktmpdir('season-board-probe') }

  after(:each) { FileUtils.rm_rf(data_dir) }

  def big_lt2(fin_id)
    lt2_hash(fin_id:, results: true).merge(
      'sections' => Array.new(2000) { |i| { 'title' => "section #{i}", 'rows' => [{ 'name' => 'x' * 40 }] } }
    )
  end

  describe '#call (small files, full parse)' do
    it 'reads the FIN id from the results URL, else from the manifest URL' do
      path = write_json('results.new', 'a.json', lt2_hash(fin_id: 150_091))
      expect(probe.call(path, full: true)).to eq(fin_event_id: '150091', meeting_only: false, has_results: false, unparsable: false, pdf_derived: false)
      path = write_json('results.new', 'b.json', lt2_hash(fin_id: 150_092, manifest_only_url: true))
      expect(probe.call(path, full: true)[:fin_event_id]).to eq('150092')
    end

    it 'detects results (LT2 sections rows / LT4 event results) & meeting_only' do
      lt2 = write_json('results.new', 'a.json', lt2_hash(results: true))
      lt4 = write_json('results.new', 'a-lt4.json', lt4_hash(meeting_only: true))
      expect(probe.call(lt2, full: true)).to include(has_results: true, fin_event_id: nil)
      expect(probe.call(lt4, full: true)).to include(has_results: false, meeting_only: true)
    end

    it 'ignores non-FIN URLs' do
      path = write_json('results.new', 'a-lt4.json', lt4_hash(results: true).merge('meetingURL' => 'https://nuoto.ficr.it/#/NUO/x'))
      expect(probe.call(path, full: true)[:fin_event_id]).to be_nil
    end

    it 'falls back to bounded reads on invalid JSON & never raises' do
      path = write_file('results.new', 'broken.json', %({"meetingURL":"#{results_url(150_093)}", "sections": [ ...))
      # (0.10.104: flagged unparsable, so that no clean-up ever takes it for a result-free crawl)
      expect(probe.call(path, full: true)).to include(fin_event_id: '150093', has_results: false, unparsable: true)
      expect(probe.call(File.join(data_dir, 'missing.json'), full: true)).to eq(fin_event_id: nil, meeting_only: false, has_results: false,
                                                                                unparsable: false, pdf_derived: false)
    end

    it 'flags an LT2 written by the PDF scan (a ranking or stats section)' do
      ranking = lt2_hash(fin_id: 150_097).merge('sections' => [{ 'title' => 'Classifica', 'ranking' => true, 'rows' => [{ 'team' => 'x' }] }])
      expect(probe.call(write_json('results.new', 'r.json', ranking), full: true)).to include(pdf_derived: true, has_results: false)
      expect(probe.call(write_json('results.new', 'c.json', lt2_hash(fin_id: 150_097)), full: true)).to include(pdf_derived: false)
    end

    it 'flags an LT4 written by the PDF extraction (_meta.source pdf_profile), with its results and FIN id' do
      extracted = lt4_hash(fin_id: 150_098, results: true).merge('_meta' => { 'warnings' => [], 'source' => 'pdf_profile', 'profile' => 'fin' })
      expect(probe.call(write_json('results.new', 'x-res-lt4.json', extracted), full: true))
        .to eq(fin_event_id: '150098', meeting_only: false, has_results: true, unparsable: false, pdf_derived: true)
      crawled = lt4_hash(fin_id: 150_098, results: true).merge('_meta' => { 'source' => 'crawler' })
      expect(probe.call(write_json('results.new', 'y-lt4.json', crawled), full: true)).to include(pdf_derived: false)
    end
  end

  describe '#call (bounded reads)' do
    it 'reads the URLs from the head of a large file and assumes results' do
      path = write_json('results.new', 'big.json', big_lt2(150_094))
      expect(File.size(path)).to be > described_class::CHUNK_BYTES * 2
      stub_const("#{described_class}::FULL_PARSE_MAX_BYTES", 1024)
      expect(probe.call(path, full: true)).to eq(fin_event_id: '150094', meeting_only: false, has_results: true, unparsable: false, pdf_derived: false)
    end

    it 'finds the PDF extraction marker in the tail of a large LT4' do
      events = Array.new(800) { |i| { 'eventCode' => '50SL', 'results' => [{ 'swimmer' => "x#{i}" * 40, 'timing' => '30.12' }] } }
      extracted = lt4_hash(fin_id: 150_099).merge('events' => events,
                                                  '_meta' => { 'warnings' => Array.new(300) { |i| "warning #{i}" }, 'source' => 'pdf_profile' })
      path = write_json('results.new', 'big-res-lt4.json', extracted)
      expect(File.size(path)).to be > described_class::CHUNK_BYTES * 2
      stub_const("#{described_class}::FULL_PARSE_MAX_BYTES", 1024)
      expect(probe.call(path, full: true)).to include(fin_event_id: '150099', has_results: true, pdf_derived: true)
    end

    it 'never reports results with full: false' do
      path = write_json('results.done', 'a.json', lt2_hash(fin_id: 150_095, results: true))
      expect(probe.call(path, full: false)).to eq(fin_event_id: '150095', meeting_only: false, has_results: false, unparsable: false, pdf_derived: false)
    end

    it 'unescapes JSON-escaped URLs' do
      path = write_file('results.done', 'a.json', %({"layoutType":2,"meetingURL":"#{results_url(150_096).gsub('/', '\\/')}"}))
      expect(probe.call(path, full: false)[:fin_event_id]).to eq('150096')
    end
  end

  it 'detects the layout type from the content' do
    expect(probe.layout_type(write_json('results.new', 'a.json', lt4_hash))).to eq(4)
    expect(probe.layout_type(write_json('results.new', 'b.json', lt2_hash))).to eq(2)
  end
end
