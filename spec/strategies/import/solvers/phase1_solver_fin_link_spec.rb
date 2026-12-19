# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# 0.20.30: a provider crawl (FICR, Go&Swim) linked to its board row carries the FIN event id as '_meta.fin_event_id';
# Phase 1 keeps it ('fin_event_id' in its data) and uses it as a FIN URL would: the meeting the calendar row of that
# FIN event points to is selected.
RSpec.describe Import::Solvers::Phase1Solver do
  let(:season) { GogglesDb::Season.find(242) }
  let(:tmp_dir) { Dir.mktmpdir('phase1-fin-link-') }
  let(:source_path) { File.join(tmp_dir, season.id.to_s, '2025-03-15-Trofeo_ZZ_di_Prova-lt4.json') }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:lt4) do
    { 'layoutType' => 4, 'meetingName' => 'Trofeo ZZ di Prova', 'meetingURL' => 'https://nuoto.ficr.it/#/NUO/x', 'dates' => '2025-03-15',
      'place' => 'Somewhere', 'seasonId' => season.id, 'swimmers' => {}, 'teams' => {}, 'events' => [] }
  end

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase1_data
    described_class.new(season:).build!(source_path:, lt_format: 4)
    JSON.parse(File.read(DataFix::SourceResolver.new.default_phase_path_for(source_path, 1)))['data']
  end

  def write_source!(hash)
    FileUtils.mkdir_p(File.dirname(source_path))
    File.write(source_path, JSON.pretty_generate(hash))
  end

  it 'keeps the FIN event id of a linked crawl and selects the meeting of its calendar row' do
    FactoryBot.create(:calendar, season:, meeting:, results_code: '990123')
    write_source!({ '_meta' => { 'fin_event_id' => '990123' } }.merge(lt4))

    data = phase1_data
    expect(data['fin_event_id']).to eq('990123')
    expect(data['id']).to eq(meeting.id)
  end

  it 'adds nothing for a crawl without a link' do
    write_source!(lt4)
    expect(phase1_data).not_to have_key('fin_event_id')
    expect(JSON.parse(File.read(DataFix::SourceResolver.new.default_phase_path_for(source_path, 1)))['_meta']).not_to have_key('source_choice')
  end

  # 0.20.31 (DataFix::SourceChoiceLookup)
  context 'with the crawl in results.new/<season> of a data root' do
    let(:source_path) { File.join(tmp_dir, 'results.new', season.id.to_s, '2025-03-15-Trofeo_ZZ_di_Prova-lt4.json') }

    it "records the source rule in the step's _meta (no result PDF: the crawl of a passed provider stands in)" do
      write_source!({ '_meta' => { 'fin_event_id' => '990123' } }.merge(lt4))
      phase1_data
      meta = JSON.parse(File.read(DataFix::SourceResolver.new.default_phase_path_for(source_path, 1)))['_meta']
      expect(meta['source_choice']).to eq('source' => 'crawl', 'reason' => 'no_pdf', 'pdf' => nil, 'provider' => 'ficr',
                                          'crawl' => '2025-03-15-Trofeo_ZZ_di_Prova-lt4.json')
    end
  end
end
