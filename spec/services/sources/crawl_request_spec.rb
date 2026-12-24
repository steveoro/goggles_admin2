# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::CrawlRequest do
  let(:data_root) { Pathname.new(Dir.mktmpdir('crawl-request-')) }
  let(:guard) { Sources::FileGuard.new(root: data_root) }
  let(:season_id) { 242 }

  def request(kind, **values) = described_class.from({ kind:, season_id: }.merge(values))

  after(:each) { FileUtils.rm_rf(data_root) }

  describe 'URL checks per kind (the Pull page base URLs, now Sources::CrawlKinds)' do
    {
      'fin_meeting' => ['https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/150091:x.html',
                        ['https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/',
                         'https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/ (+<LINK>)',
                         'https://fin2025.microplustiming.com/x.php']],
      'microplus' => ['https://fin2025.microplustiming.com/MA_2025_06_24-29_Riccione.php',
                      ['https://fin2025.microplustiming.com/', 'https://fin2025.microplustiming.com/ (+<PAGE>.php)',
                       'https://microplustiming.com.evil.example/x.php', 'ftp://fin2025.microplustiming.com/x.php']],
      'ficr' => ["https://nuoto.ficr.it/#/NUO/tempi/25'%20TROFEO%20ACSI%20CITTA'%20DI%20BRESCIA/2023/29/5/AAF/3",
                 ['https://nuoto.ficr.it/', 'https://nuoto.ficr.it.evil.example/#/NUO/x']],
      'goandswim' => ['https://risultati.goandswim.it/evento/5ce2d74fd05d4a659b511251caec6132',
                      ['https://risultati.goandswim.it/', 'https://risultati.goandswim.it/evento/ (+<EVENT_ID>)', 'https://goandswim.it/evento/x']]
    }.each do |kind, (valid_url, invalid_urls)|
      it "accepts a #{kind} meeting URL and refuses placeholders and other sites" do
        expect(request(kind, url: valid_url).errors(guard:)).to be_empty
        invalid_urls.each do |url|
          expect(request(kind, url:).errors(guard:)).to eq([:"invalid_url_#{kind}"]), url
        end
        expect(request(kind, url: nil).errors(guard:)).to eq([:"invalid_url_#{kind}"])
      end
    end
  end

  it 'refuses an unknown kind or season' do
    expect(request('ftp', url: 'x').errors(guard:)).to eq([:unknown_kind])
    expect(described_class.from(kind: 'ficr', season_id: 0, url: 'https://nuoto.ficr.it/#/NUO/x').errors(guard:)).to eq([:unknown_season])
  end

  it 'checks the FIN calendar menu item and season text' do
    expect(request('calendar', sub_menu_type: 'Riepilogo Eventi', year_text: '2023/2024').errors(guard:)).to be_empty
    expect(request('calendar', sub_menu_type: 'Nope', year_text: '23/24').errors(guard:)).to eq(%i[invalid_sub_menu invalid_year_text])
  end

  describe 'a calendar CSV crawl' do
    let(:csv) { data_root.join('calendar.new', season_id.to_s, 'cal.csv') }

    before(:each) do
      FileUtils.mkdir_p(csv.dirname)
      FileUtils.cp(file_fixture('files/calendar_sample.csv'), csv)
    end

    it 'accepts a CSV of calendar.new/<season> and refuses anything else' do
      expect(request('calendar_results', file_path: csv.to_s).errors(guard:)).to be_empty
      done = data_root.join('calendar.done', season_id.to_s, 'cal.csv')
      FileUtils.mkdir_p(done.dirname)
      FileUtils.cp(csv, done)
      other_season = data_root.join('calendar.new', '262', 'cal.csv')
      FileUtils.mkdir_p(other_season.dirname)
      FileUtils.cp(csv, other_season)
      [done, other_season, '/etc/passwd', 'calendar.new/242/../../../outside.csv'].each do |path|
        expect(request('calendar_results', file_path: path.to_s).errors(guard:)).to eq([:invalid_calendar_file]), path.to_s
      end
    end

    it 'times out after 30 minutes per meeting, at most 12 hours, and uses the season result layout' do
      req = request('calendar_results', file_path: csv.to_s)
      expect(req.meeting_count).to eq(10)
      expect(req.timeout).to eq(5.hours)
      allow(CrawlerCalendar::Sheet).to receive(:new).and_return(instance_double(CrawlerCalendar::Sheet, row_count: 100))
      expect(req.timeout).to eq(12.hours)
      expect(Sources::CrawlKinds.result_layout_for(172)).to eq(1)
      expect(Sources::CrawlKinds.result_layout_for(242)).to eq(2)
    end
  end

  it 'keys the activity entry by kind and target, and labels it' do
    req = request('microplus', url: 'https://fin2025.microplustiming.com/x.php')
    expect(req.key).to eq(SeasonBoard::ActivityLog.source_key('crawl:microplus', 'https://fin2025.microplustiming.com/x.php'))
    expect(req.label).to eq(I18n.t('sources.crawl.labels.microplus', detail: 'fin2025.microplustiming.com/x.php'))
    expect(req.to_job_args).to eq(kind: 'microplus', season_id:, url: 'https://fin2025.microplustiming.com/x.php')
    expect(req.timeout).to eq(30.minutes)
    expect(req.fin_server?).to be false
    expect(request('fin_meeting', url: 'x')).to be_fin_server
  end

  describe 'the FIN event id of a provider crawl (the board row it belongs to)' do
    let(:client) { instance_double(CrawlerClient) }

    it 'carries the id of a FICR or Go&Swim crawl to the job and the crawler, digits only', :aggregate_failures do
      ficr = request('ficr', url: 'https://nuoto.ficr.it/#/NUO/x', fin_event_id: '0150091')
      gas = request('goandswim', url: 'https://risultati.goandswim.it/evento/abc', fin_event_id: 150_091)
      expect(ficr.fin_event_id).to eq('150091')
      expect(ficr.to_job_args).to include(fin_event_id: '150091')
      expect(gas.fin_event_id).to eq('150091')

      allow(client).to receive(:pull_ficr)
      allow(client).to receive(:pull_goandswim)
      ficr.start!(client)
      gas.start!(client)
      expect(client).to have_received(:pull_ficr).with(season_id:, url: 'https://nuoto.ficr.it/#/NUO/x', fin_event_id: '150091')
      expect(client).to have_received(:pull_goandswim).with(season_id:, url: 'https://risultati.goandswim.it/evento/abc', fin_event_id: '150091')
    end

    it 'drops an id that is not digits, or given to another kind' do
      expect(request('ficr', url: 'https://nuoto.ficr.it/#/NUO/x', fin_event_id: '15x').fin_event_id).to be_nil
      expect(request('fin_meeting', url: 'x', fin_event_id: '150091').fin_event_id).to be_nil
      expect(request('ficr', url: 'https://nuoto.ficr.it/#/NUO/x').to_job_args).not_to have_key(:fin_event_id)
    end
  end

  describe 'a page of the new Microplus app (JSON files, every nation, no pool length)' do
    let(:url) { 'https://results.microplustimingservices.com/MasterSamorin2026/#/schedule-bydate-json/1/*' }
    let(:old_url) { 'https://fin2025.microplustiming.com/MA_2025_06_24-29_Riccione.php' }
    let(:client) { instance_double(CrawlerClient, pull_microplus: nil) }

    def season_of(code) = FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:)).id

    it 'needs the pool length: Data-Fix would take a blank one for a 25 m pool', :aggregate_failures do
      expect(request('microplus', url:, pool_length: '50').errors(guard:)).to be_empty
      expect(request('microplus', url:, pool_length: 25).errors(guard:)).to be_empty
      [nil, '', '33', '50 m'].each do |pool_length|
        expect(request('microplus', url:, pool_length:).errors(guard:)).to eq([:missing_pool_length]), pool_length.inspect
      end
      expect(request('microplus', url: 'https://results.microplustimingservices.com/', pool_length: '50').errors(guard:)).to eq([:invalid_url_microplus])
    end

    it 'asks the crawler for the Italian and San Marino rows only in a FINA or LEN season', :aggregate_failures do
      %w[MASFINA MASLEN].each do |code|
        id = season_of(code)
        described_class.from(kind: 'microplus', season_id: id, url:, pool_length: '50').start!(client)
        expect(client).to have_received(:pull_microplus).with(season_id: id, url:, target_event: nil, pool_length: '50', nations: %w[ITA SMR])
      end
      request('microplus', url:, pool_length: '50').start!(client)
      expect(client).to have_received(:pull_microplus).with(season_id:, url:, target_event: nil, pool_length: '50', nations: [])
    end

    it 'carries the pool length to the job', :aggregate_failures do
      args = request('microplus', url:, pool_length: '50').to_job_args
      expect(args).to eq(kind: 'microplus', season_id:, url:, pool_length: '50')
      expect(described_class.from(args).errors(guard:)).to be_empty
    end

    it 'leaves an old page as it was: its crawler reads the pool length', :aggregate_failures do
      old = request('microplus', url: old_url, pool_length: '50')
      expect(old.errors(guard:)).to be_empty
      expect(old.to_job_args).to eq(kind: 'microplus', season_id:, url: old_url)
      old.start!(client)
      expect(client).to have_received(:pull_microplus).with(season_id:, url: old_url, target_event: nil)
    end
  end
end
