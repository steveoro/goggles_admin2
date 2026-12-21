# frozen_string_literal: true

require 'rails_helper'

# 0.20.30: the link of a provider crawl (FICR, Go&Swim) to its board row, '_meta.fin_event_id' in the LT4. The rows are
# plain stand-ins of the board rows (the snapshot rows answer the same readers).
RSpec.describe Sources::CrawlLink do
  subject(:link) { described_class.new(season_id: 262, data_root:, rows:) }

  let(:data_root) { Pathname.new(Dir.mktmpdir('crawl-link-')) }
  let(:board_row) { Struct.new(:fin_event_id, :name, :place, :first_date, :last_date, keyword_init: true) }
  let(:day) { Date.new(2026, 11, 8) }
  let(:rows) do
    [board_row.new(fin_event_id: '150096', name: '17° Trofeo Città di Saronno', place: 'Saronno (VA)', first_date: day, last_date: day),
     board_row.new(fin_event_id: '150097', name: '2° Trofeo Nuoto Master Sporting', place: 'Palermo', first_date: day, last_date: day),
     board_row.new(fin_event_id: '150093', name: 'Memorial Lalla Cecchi', place: 'Trieste', first_date: day, last_date: day),
     board_row.new(fin_event_id: '150170', name: 'Distanze Speciali Master Lazio', place: 'Anzio (RM)', first_date: day - 8, last_date: day),
     board_row.new(fin_event_id: '150100', name: '23° Trofeo De Akker', place: 'Bologna', first_date: day + 7, last_date: day + 7)]
  end

  after(:each) { FileUtils.rm_rf(data_root) }

  # A crawl LT4 in results.new/262 (+options+: date, place, url, meta).
  def crawl!(name, meeting_name:, **options)
    path = data_root.join('results.new', '262', name)
    FileUtils.mkdir_p(path.dirname)
    hash = { 'title' => meeting_name, 'dates' => options.fetch(:date, '2026-11-08'), 'place' => options.fetch(:place, ''), 'meetingName' => meeting_name,
             'layoutType' => 4, 'meetingURL' => options.fetch(:url, 'https://nuoto.ficr.it/#/NUO/x'), 'swimmers' => {}, 'teams' => {},
             'events' => [{ 'eventCode' => '50SL', 'results' => [{ 'swimmer' => 'x', 'timing' => '30.12' }] }] }
    hash['_meta'] = options[:meta] if options[:meta]
    File.write(path, JSON.pretty_generate(hash))
    path
  end

  describe '#proposals' do
    it 'proposes for each unlinked provider crawl the one row of its date sharing the most of its name and place' do
      saronno = crawl!('2026-11-08-17_TROFEO_MASTER_CITTA_DI_SARONNO-lt4.json', meeting_name: "17° TROFEO MASTER CITTA' DI SARONNO", place: 'Saronno')
      sporting = crawl!('2026-11-08-II_TrofeoMaster_Sporting-lt4.json', meeting_name: 'II TrofeoMaster Sporting', place: 'Palermo',
                                                                        url: 'https://risultati.goandswim.it/evento/abc')
      proposals = link.proposals.to_h { |proposal| [proposal.path, proposal.row&.fin_event_id] }
      expect(proposals).to eq(saronno.to_s => '150096', sporting.to_s => '150097')
      expect(link.proposals.map(&:provider)).to contain_exactly('ficr', 'goandswim')
    end

    it 'proposes no row on a tie, without a shared word or place, or on another date' do
      tie = crawl!('2026-11-08-tie-lt4.json', meeting_name: 'Trofeo Saronno Sporting')
      none = crawl!('2026-11-08-none-lt4.json', meeting_name: 'Trofeo Master Qualunque')
      later = crawl!('2026-11-22-later-lt4.json', meeting_name: '17 Trofeo Saronno', date: '2026-11-22')
      expect(link.proposals.to_h { |proposal| [proposal.path, proposal.row] }).to eq(tie.to_s => nil, none.to_s => nil, later.to_s => nil)
    end

    it 'takes a row whose dates span the crawl date, and lists neither a linked crawl nor a FIN crawl' do
      lazio = crawl!('2026-11-05-lazio-lt4.json', meeting_name: 'Distanze Speciali Lazio', date: '2026-11-05')
      crawl!('2026-11-08-linked-lt4.json', meeting_name: 'Memorial Lalla Cecchi', meta: { 'fin_event_id' => '150093' })
      crawl!('2026-11-08-fin.json', meeting_name: 'Memorial Lalla Cecchi',
                                    url: 'https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/150093:m.html')
      expect(link.proposals.map { |proposal| [proposal.path, proposal.row&.fin_event_id] }).to eq([[lazio.to_s, '150170']])
    end
  end

  describe '#link!' do
    let(:user) { FactoryBot.build_stubbed(:user, id: 77) }

    it "writes the FIN event id first in the crawl's _meta, keeps the rest, and records the link" do
      path = crawl!('2026-11-08-saronno-lt4.json', meeting_name: 'Saronno', meta: { 'category_rule' => 'year_of_birth' })
      before = JSON.parse(File.read(path))
      outcome = link.link!(path: link.relative(path), fin_event_id: '0150096', user_id: user.id)

      data = JSON.parse(File.read(path))
      expect(outcome).to have_attributes(fin_event_id: '150096', path: path.to_s)
      expect(data.keys.first).to eq('_meta')
      expect(data['_meta']).to include('fin_event_id' => '150096', 'category_rule' => 'year_of_birth')
      expect(data['_meta']['fin_event_link']).to include('user_id' => 77, 'at' => be_present)
      expect(data.except('_meta')).to eq(before.except('_meta'))
      expect(SeasonBoard::SourceProbe.new.call(path.to_s, full: true)).to include(fin_event_id: '150096', provider: 'ficr')
      expect(Ops::Event.order(:id).last).to have_attributes(kind: 'sources.crawl_linked', subject_key: '150096', season_id: 262)
      expect(I18n.t('ops.events.sources.crawl_linked')).not_to include('translation missing')
    end

    it 'leaves the steps reading the link stale (1: meeting and calendar of the FIN event; 3: the roster of that meeting) and rebases step 2' do
      path = crawl!('2026-11-08-saronno-lt4.json', meeting_name: 'Saronno')
      [1, 2, 3].each { |phase| PhaseFileManager.new(path.to_s.sub('.json', "-phase#{phase}.json")).write!(data: { 'name' => 'Saronno' }, meta: {}) }
      pipeline = DataFix::Pipeline.for(path.to_s, progress: Import::Progress::Null.new, actor: :auto)
      [1, 2, 3].each { |phase| pipeline.send(:stamp_built!, phase) }

      link.link!(path: link.relative(path), fin_event_id: '150096', user_id: 1)
      linked = DataFix::Pipeline.for(path.to_s, progress: Import::Progress::Null.new)
      expect(linked.stale?(1)).not_to be_empty
      expect(linked.stale?(3)).not_to be_empty
      expect(linked.stale?(2)).to eq([])
    end

    it 'refuses a FIN crawl, an id that is not a FIN event id, a file outside results.new and a source being built' do
      fin = crawl!('2026-11-08-fin-lt4.json', meeting_name: 'x', url: 'https://www.federnuoto.it/x') # (refused by its provider)
      ficr = crawl!('2026-11-08-ficr-lt4.json', meeting_name: 'x')
      expect { link.link!(path: link.relative(fin), fin_event_id: '150096', user_id: 1) }.to raise_error(described_class::Refused)
      expect { link.link!(path: link.relative(ficr), fin_event_id: 'x1', user_id: 1) }.to raise_error(described_class::Refused)
      expect { link.link!(path: '../outside.json', fin_event_id: '150096', user_id: 1) }.to raise_error(Sources::FileGuard::Refused)

      Ops::PipelineSource.create!(season_id: 262, base: Ops::PipelineSource.base_for(ficr.to_s), source_path: ficr.to_s,
                                  lease_owner: 'job-1', lease_expires_at: 5.minutes.from_now)
      expect { link.link!(path: link.relative(ficr), fin_event_id: '150096', user_id: 1) }.to raise_error(described_class::Refused)
      expect(JSON.parse(File.read(ficr))).not_to have_key('_meta')
    end

    # (0.20.46) the ops DB unreadable is not a source being built
    it 'says so when the ops DB cannot be read' do
      ficr = crawl!('2026-11-08-ficr-lt4.json', meeting_name: 'x')
      allow(Ops).to receive(:available?).and_return(false)
      expect { link.link!(path: link.relative(ficr), fin_event_id: '150096', user_id: 1) }
        .to raise_error(described_class::Refused, I18n.t('sources.crawl_link.refused.ops_unavailable'))
      expect(JSON.parse(File.read(ficr))).not_to have_key('_meta')
    end

    it 'refuses a source with a pending prepare run or a commit in progress, as the Archive button does', :aggregate_failures do
      ficr = crawl!('2026-11-08-ficr-lt4.json', meeting_name: 'x')
      base = Ops::PipelineSource.base_for(ficr.to_s)
      source = Ops::PipelineSource.create!(season_id: 262, base:, source_path: ficr.to_s, stage: 'committing')
      expect { link.link!(path: link.relative(ficr), fin_event_id: '150096', user_id: 1) }
        .to raise_error(described_class::Refused, I18n.t('sources.crawl_link.refused.busy'))

      source.update!(stage: 'new')
      Ops::PipelineRun.create!(kind: 'prepare', subject_key: base, origin: 'auto', status: 'queued', pipeline_source: source)
      expect { link.link!(path: link.relative(ficr), fin_event_id: '150096', user_id: 1) }.to raise_error(described_class::Refused)
      expect(JSON.parse(File.read(ficr))).not_to have_key('_meta')
    end

    it 'refuses a phase file of a provider crawl (only the crawl LT4 is linked)' do
      ficr = crawl!('2026-11-08-ficr-lt4.json', meeting_name: 'x')
      phase = Pathname.new(ficr.to_s.sub('.json', '-phase1.json'))
      FileUtils.cp(ficr, phase)
      expect { link.link!(path: link.relative(phase), fin_event_id: '150096', user_id: 1) }
        .to raise_error(described_class::Refused, I18n.t('sources.crawl_link.refused.not_provider_crawl'))
    end

    it 'refuses a crawl it cannot read (a half-written JSON) instead of failing' do
      ficr = crawl!('2026-11-08-ficr-lt4.json', meeting_name: 'x')
      File.write(ficr, File.read(ficr)[0..-20]) # (cut after its meetingURL: the provider is still read)
      expect { link.link!(path: link.relative(ficr), fin_event_id: '150096', user_id: 1) }
        .to raise_error(described_class::Refused, I18n.t('sources.crawl_link.refused.unreadable'))
    end
  end
end
