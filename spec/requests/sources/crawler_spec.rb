# frozen_string_literal: true

require 'rails_helper'

# Crawler tab (ported from the former Pull page specs: the page, the FIN watcher preset, the "Start crawler" button).
RSpec.describe 'Sources crawler tab' do
  include_context 'with a Sources data root'

  def html = response.parsed_body

  before(:each) do
    allow(CrawlerClient).to receive(:new).and_raise('no crawler HTTP call in a page request')
    allow(RestClient::Request).to receive(:execute).and_raise('no HTTP call in a page request')
  end

  it 'renders one form per crawl kind (with real URL fields), the server state and the activity frame' do
    get(sources_crawler_path(season_id: 242))
    expect(response).to have_http_status(:success)
    Sources::CrawlKinds::URL_KINDS.each do |kind|
      form = html.at_css("form#frm-sources-crawl-#{kind.dasherize}")
      expect(form['action']).to eq(sources_crawls_path)
      expect(form.at_css('input[name="url"][type="url"]')['placeholder']).to eq(Sources::CrawlKinds::EXAMPLES[kind])
    end
    expect(html.at_css('form#frm-sources-crawl-microplus input[name="target_event"]')).to be_present
    expect(html.at_css('form#frm-sources-crawl-calendar select[name="sub_menu_type"]')).to be_present
    expect(response.body).not_to include('(+<LINK>)')
    expect(html.css("#sources-crawler-status, turbo-frame#sources-crawler-activity[src='#{sources_crawler_activity_path}'], #btn-sources-start-crawler").size)
      .to eq(3)
  end

  it 'asks the pool length of a Microplus crawl only, blank by default', :aggregate_failures do
    get(sources_crawler_path(season_id: 242))
    options = html.css('form#frm-sources-crawl-microplus select[name="pool_length"] option')
    expect(options.pluck('value')).to eq(['', '25', '50'])
    expect(options.pluck('selected').compact).to be_empty
    expect(html.css('select[name="pool_length"]').size).to eq(1)
  end

  it 'presets the FIN calendar menu item (the watcher "Pull calendar" link)' do
    get(sources_crawler_path(sub_menu_type: 'Riepilogo Eventi'))
    expect(response.body).to include('<option selected="selected" value="Riepilogo Eventi">')
  end

  it 'lists the calendar CSVs of the season for a whole-file crawl' do
    write_data('calendar.new/242/cal.csv', 'startURL,date\n')
    get(sources_crawler_path(season_id: 242))
    expect(html.css('#sources-crawl-calendar-file option').map(&:text)).to eq(['cal.csv'])
  end

  it 'shows the queued and running crawls and the latest manual crawls in the activity frame' do
    log = SeasonBoard::ActivityLog.new
    key = SeasonBoard::ActivityLog.source_key('crawl:ficr', 'u')
    log.queue!(key, kind: :crawl, origin: :manual, label: 'FICR nuoto.ficr.it/x')
    log.queue!('150091', kind: :crawl, origin: :auto)
    log.start!('150091', kind: :crawl)
    get(sources_crawler_activity_path)
    expect(response).to have_http_status(:success)
    expect(html.at_css('turbo-frame#sources-crawler-activity')).to be_present
    expect(html.at_css('#sources-crawler-recent').text).to include('FICR nuoto.ficr.it/x')
    expect(html.at_css('[data-live-busy="true"]')).to be_present
    expect(html.at_css('#season-board-activity').text).to include(I18n.t('season_board.strip.queued', count: 1))
  end

  it 'starts the crawler server when needed (POST /sources/crawler/start)' do
    launcher = instance_double(CrawlerLauncher, ensure_running!: :already_running)
    allow(CrawlerLauncher).to receive(:new).and_return(launcher)
    post(sources_crawler_start_path)
    expect(launcher).to have_received(:ensure_running!)
    expect(response).to redirect_to(sources_crawler_path(season_id: SeasonDefaults.default_season_id))
    expect(flash[:notice]).to eq(I18n.t('federnuoto_watch.crawler.already_running'))
  end

  # 0.20.30: the link of a provider crawl (FICR, Go&Swim) to its board row
  describe 'board rows of the provider crawls' do
    let(:day) { Date.new(2026, 11, 8) }
    let(:board_row) { Struct.new(:fin_event_id, :name, :place, :first_date, :last_date, keyword_init: true) }
    let(:rows) do
      [board_row.new(fin_event_id: '150096', name: '17° Trofeo Città di Saronno', place: 'Saronno (VA)', first_date: day, last_date: day),
       board_row.new(fin_event_id: '150097', name: '2° Trofeo Nuoto Master Sporting', place: 'Palermo', first_date: day, last_date: day),
       board_row.new(fin_event_id: nil, name: 'No link', place: 'X', first_date: day, last_date: day)]
    end
    let(:crawl_file) { 'results.new/262/2026-11-08-17_TROFEO_MASTER_CITTA_DI_SARONNO-lt4.json' }

    before(:each) do
      allow(SeasonBoard::Snapshot).to receive(:read).and_return(instance_double(SeasonBoard::Snapshot::Summary, rows:))
      allow(SeasonBoard::Notifier).to receive(:ping)
      write_data(crawl_file, JSON.generate('dates' => '2026-11-08', 'place' => 'Saronno', 'meetingName' => "17° TROFEO MASTER CITTA' DI SARONNO",
                                           'layoutType' => 4, 'meetingURL' => 'https://nuoto.ficr.it/#/NUO/x', 'events' => []))
    end

    it 'offers the rows with a FIN id on the FICR and Go&Swim forms, blank by default' do
      get(sources_crawler_path(season_id: 262))
      %w[ficr goandswim].each do |kind|
        options = html.css("form#frm-sources-crawl-#{kind} select[name='fin_event_id'] option")
        expect(options.map { |option| option['value'].to_s }).to eq(['', '150096', '150097'])
        expect(options.find { |option| option['selected'] }).to be_nil
      end
      expect(html.at_css("form#frm-sources-crawl-microplus select[name='fin_event_id']")).to be_nil
    end

    it 'lists an unlinked crawl with its proposed row, and links it on submit' do
      get(sources_crawler_path(season_id: 262))
      form = html.at_css('#sources-crawl-links form')
      expect(form['action']).to eq(sources_crawl_links_path)
      expect(form.at_css('input[name="path"]')['value']).to eq(crawl_file)
      expect(form.at_css('select[name="fin_event_id"] option[selected]')['value']).to eq('150096')

      post(sources_crawl_links_path, params: { season_id: 262, path: crawl_file, fin_event_id: '150096' })
      expect(response).to redirect_to(sources_crawler_path(season_id: 262))
      expect(flash[:notice]).to eq(I18n.t('sources.crawl_link.linked', file: File.basename(crawl_file), fin_event_id: '150096'))
      expect(JSON.parse(data_root.join(crawl_file).read).dig('_meta', 'fin_event_id')).to eq('150096')
      get(sources_crawler_path(season_id: 262))
      expect(html.at_css('#sources-crawl-links form')).to be_nil
    end

    it 'rebuilds the board summary when none is stored (dropped by a link or a crawl), so the rows stay offered' do
      allow(SeasonBoard::Snapshot).to receive_messages(read: nil, fetch: instance_double(SeasonBoard::Snapshot::Summary, rows:))
      get(sources_crawler_path(season_id: 262))
      expect(html.css("form#frm-sources-crawl-ficr select[name='fin_event_id'] option").map { |option| option['value'].to_s }).to eq(['', '150096', '150097'])
      expect(html.at_css('#sources-crawl-links select[name="fin_event_id"] option[selected]')['value']).to eq('150096')
    end

    it 'refuses a link with a message, writing nothing' do
      post(sources_crawl_links_path, params: { season_id: 262, path: crawl_file, fin_event_id: 'x' })
      expect(flash[:alert]).to include(I18n.t('sources.crawl_link.refused.not_fin_event_id'))
      post(sources_crawl_links_path, params: { season_id: 262, path: '../../etc/passwd', fin_event_id: '150096' })
      expect(flash[:alert]).to be_present
      expect(JSON.parse(data_root.join(crawl_file).read)).not_to have_key('_meta')
    end
  end
end
