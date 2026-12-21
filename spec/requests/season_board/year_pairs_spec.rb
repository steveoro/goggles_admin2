# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) The Season board by year pair: the current pair is the board of the latest FIN season with the other
# seasons of its championship year slotted in by date; a past pair lists the rows of its seasons, read-only.
RSpec.describe 'Season board year pairs' do
  include AdminSignInHelpers
  include ActiveSupport::Testing::TimeHelpers

  # (the factory seasons are in 2031-2035, clear of the real ones: the clock runs in 2036, so their rows are past)
  around(:each) { |example| travel_to(Time.zone.local(2036, 1, 10, 12)) { I18n.with_locale(:en) { example.run } } }

  def season_of(code, from, to)
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date: Date.parse(from), end_date: Date.parse(to))
  end

  def board_row(fin_event_id, date)
    SeasonBoard::Row.new(
      fin_event_id:, key: "k#{fin_event_id}", date_text: date.strftime('%d/%m'), first_date: date, last_date: date, year: date.year.to_s,
      name: "Trofeo #{fin_event_id}", place: 'Roma', url: "https://www.federnuoto.it/#/risultati/#{fin_event_id}:t", info: nil,
      calendar_id: nil, meeting_id: nil, meeting_description: nil, meeting_header_date: nil, mir_count: 0, mrr_count: 0,
      results_acquired: false, state: :link_not_crawled, state_detail: {}, next_action: nil, activity: { crawl: nil, extract: nil },
      busy: false, flags: [], calendar: nil, disk_entry: nil
    )
  end

  let(:data_dir) { Dir.mktmpdir('season-board-pairs') }
  let!(:board_season) { season_of('MASFIN', '2034-10-01', '2035-09-30') }
  let!(:len) { season_of('MASLEN', '2035-02-20', '2035-03-02') }
  let!(:past_csi) { season_of('MASCSI', '2032-10-01', '2033-09-30') }
  let!(:past_cal) do
    FactoryBot.create(:calendar_with_blank_meeting, season: past_csi, scheduled_date: '2032-11-07', meeting_name: 'Trofeo Passato')
  end
  let(:result) do
    SeasonBoard::Builder::Result.new(
      season: board_season, rows: [board_row('1', Date.new(2034, 11, 9)), board_row('2', Date.new(2035, 3, 15))], orphans: [],
      unmatched_sources: [], snapshot_checked_at: Time.zone.now, warnings: [], active_activities: []
    )
  end

  before(:each) do
    allow(SeasonBoard::Builder).to receive_messages(latest_season: board_season, new: instance_double(SeasonBoard::Builder, call: result))
    allow(SeasonBoard::DiskIndex).to receive(:default_data_dir).and_return(Pathname.new(data_dir))
    sign_in_admin(prepare_admin_user)
  end

  after(:each) { FileUtils.rm_rf(data_dir) }

  # (a method, not a let: an example may read the response of several requests)
  def page = response.parsed_body

  def table_row_ids = page.css('#season-board-table tbody tr[id]').pluck('id')

  it 'opens on the current pair and slots the LEN row of the pair by date among the board rows', :aggregate_failures do
    get(season_board_path(locale: 'en'))
    expect(response).to have_http_status(:ok)
    expect(table_row_ids).to eq(['season-board-row-1', "season-row-#{len.id}-s", 'season-board-row-2'])
    expect(page.css('#season-board-seasons [data-federation]').map { |badge| badge.text.strip }).to eq(%w[FIN LEN])
    expect(page.css('#btn-season-board-check')).to be_present
    expect(page.css('#season-board-pairs').text).to include('2034/2035')
    expect(page.css('#season-board-status-chips [data-status-chip]').pluck('data-status-chip')).to eq(%w[missing])
  end

  it 'shows a past pair with its rows and statuses, without the board-only header actions', :aggregate_failures do
    get(season_board_path(year: 2032, locale: 'en'))
    row = page.at_css("#season-row-#{past_csi.id}-c#{past_cal.id}")
    expect(row.text).to include('Trofeo Passato', 'missing', 'CSI')
    expect(table_row_ids).to eq(["season-row-#{past_csi.id}-c#{past_cal.id}"])
    expect(page.css('#btn-season-board-check, #season-board-automation, #season-board-orphans')).to be_empty
    expect(page.css('#season-board-seasons').text).to include(past_csi.description)
    expect(SeasonBoard::Builder).not_to have_received(:new)
  end

  it 'remembers the pair chosen' do
    get(season_board_path(year: 2032, locale: 'en'))
    get(season_board_path(locale: 'en'))
    expect(table_row_ids).to eq(["season-row-#{past_csi.id}-c#{past_cal.id}"])
  end

  it 'opens a link to a board row or state (dashboard, inbox, row actions) on the current pair, whatever pair was chosen', :aggregate_failures do
    get(season_board_path(year: 2032, locale: 'en'))
    get(season_board_path(row: '1', locale: 'en'))
    expect(table_row_ids).to include('season-board-row-1')
    get(season_board_path(year: 2032, locale: 'en'))
    get(season_board_path(state: 'link_not_crawled', locale: 'en'))
    expect(table_row_ids).to eq(%w[season-board-row-1 season-board-row-2])
  end

  # (final review, 0.20.48) the pair is explicit in every URL the page emits
  it 'keeps the pair of the page on its live refresh (frame=1 with its year), without storing it', :aggregate_failures do
    get(season_board_path(year: 2032, locale: 'en'))
    get(season_board_path(year: 2034, frame: 1, locale: 'en'))
    expect(table_row_ids).to include('season-board-row-1')
    get(season_board_path(locale: 'en'))
    expect(table_row_ids).to eq(["season-row-#{past_csi.id}-c#{past_cal.id}"])
  end

  it 'names the pair in every chip and toggle link, and gives the live refresh the year of the page', :aggregate_failures do
    get(season_board_path(locale: 'en'))
    hrefs = page.css('#season-board-filters a').pluck('href')
    expect(hrefs).to be_present
    expect(hrefs).to all(include('year=2034'))
    expect(page.at_css('[data-controller="season-board"]')['data-season-board-year-value']).to eq('2034')
  end

  it 'returns to the current pair after a board row action, whatever pair was chosen' do
    allow(SeasonBoard::Scheduler).to receive(:crawl!).and_return(true)
    get(season_board_path(year: 2032, locale: 'en'))
    post(season_board_crawl_path, params: { fin_event_id: '1' })
    follow_redirect!
    expect(table_row_ids).to include('season-board-row-1')
  end

  it 'opens the current pair from a link naming it (the FIN alert, the dashboard, the inbox)' do
    get(season_board_path(year: 2032, locale: 'en'))
    get(SeasonBoard::ActionPaths.current_pair_path(locale: 'en'))
    expect(table_row_ids).to include('season-board-row-1')
  end

  # (0.20.49) a pair without the board may be a later one (a FINA season already in the calendar)
  it 'subtitles a later pair without calling it past', :aggregate_failures do
    season_of('MASFINA', '2035-10-10', '2035-10-20')
    get(season_board_path(year: 2035, locale: 'en'))
    subtitle = page.at_css('main').text
    expect(subtitle).to include('Years 2035/2036')
    expect(subtitle).not_to include('past seasons')
  end

  it 'marks the current pair in Italian with a word other than the pending status' do
    expect(I18n.t('season_board.pairs.current', locale: :it)).not_to eq(I18n.t('season_board.statuses.pending', locale: :it))
  end

  it 'ignores an unknown year' do
    get(season_board_path(year: '1890', locale: 'en'))
    expect(table_row_ids).to include('season-board-row-1')
  end

  it 'filters the rows of a pair by status', :aggregate_failures do
    get(season_board_path(year: 2032, status: 'upcoming', locale: 'en'))
    expect(table_row_ids).to be_empty
    get(season_board_path(status: 'missing', locale: 'en'))
    expect(table_row_ids).to eq(["season-row-#{past_csi.id}-c#{past_cal.id}"])
  end
end
