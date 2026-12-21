# frozen_string_literal: true

require 'rails_helper'

# Results tab and the "Prepare" of a non-FIN source (phase 15).
RSpec.describe 'Sources results' do
  include_context 'with a Sources data root'

  let(:season) { GogglesDb::Season.find(242) }
  let(:fin_url) { 'https://www.federnuoto.it/home/master/circuito-supermaster/eventi-circuito-supermaster.html#/risultati/150091:x.html' }
  let!(:microplus) { write_data('results.new/242/2025-06-24-Riccione-lt4.json', { 'layoutType' => 4, 'name' => 'Riccione', 'sections' => [] }.to_json) }
  let!(:fin_source) do
    write_data('results.new/242/2025-11-08-Trofeo.json', { 'layoutType' => 2, 'name' => 'Trofeo', 'meetingURL' => fin_url, 'sections' => [] }.to_json)
  end

  def html = response.parsed_body

  def row_for(name) = html.at_css("#sources-results-table tr[data-sources-file='#{name}']")

  describe 'GET /sources/results' do
    # (the season shown is the board's: its FIN sources are prepared from the board; 0.20.49)
    before(:each) { allow(SeasonBoard::Builder).to receive(:latest_season).and_return(season) }

    it 'lists the sources of the season with their FIN id or the non-FIN badge and one primary action' do
      get(sources_results_path(season_id: season.id))
      expect(response).to have_http_status(:success)
      expect(row_for(fin_source.basename.to_s).text).to include('FIN 150091', 'LT2')
      fin_actions = row_for(fin_source.basename.to_s).css('td:last-child a.btn').map { |link| link.text.strip }
      expect(fin_actions).to include(I18n.t('sources.results.actions.open'))
      row = row_for(microplus.basename.to_s)
      expect(row.text).to include(I18n.t('sources.results.badges.non_fin'), 'LT4')
      expect(row.at_css("form[action='#{sources_prepare_path}'] button").text).to include(I18n.t('sources.results.actions.prepare'))
      expect(row.at_css("form[action='#{sources_prepare_path}'] input[name='path']")['value']).to eq('results.new/242/2025-06-24-Riccione-lt4.json')
      expect(html.at_css('#sources-tabs .nav-link.active')['id']).to eq('sources-tab-results')
    end

    # 0.10.102
    it 'labels a FIN source whose FIN id is on no row of the stored board summary' do
      Ops::Snapshot.write!(SeasonBoard::Snapshot.key_for(242), { 'season_id' => 242, 'rows' => [{ 'fin_event_id' => '150999' }] },
                           source: SeasonBoard::Snapshot::SOURCE)
      get(sources_results_path(season_id: season.id))
      badge = row_for(fin_source.basename.to_s).css('.badge').find { |node| node.text.include?('150091') }
      expect(badge.text.strip).to eq(I18n.t('sources.results.badges.off_board', fin_event_id: '150091'))
      expect(badge['title']).to eq(I18n.t('sources.results.badges.off_board_tooltip'))

      Ops::Snapshot.write!(SeasonBoard::Snapshot.key_for(242), { 'season_id' => 242, 'rows' => [{ 'fin_event_id' => '150091' }] },
                           source: SeasonBoard::Snapshot::SOURCE)
      get(sources_results_path(season_id: season.id))
      badge = row_for(fin_source.basename.to_s).css('.badge').find { |node| node.text.include?('150091') }
      expect(badge).to have_attributes(text: 'FIN 150091')
      expect(badge['title']).to eq(I18n.t('sources.results.badges.board_row'))
    end

    # (0.20.49) a season the board does not show: its FIN sources are prepared here (the board's rows of the other
    # seasons send their Prepare here too), and the FIN badge opens the board on the year pair of the season
    it 'gives a FIN source of another season Prepare and a badge opening its year pair', :aggregate_failures do
      allow(SeasonBoard::Builder).to receive(:latest_season).and_return(GogglesDb::Season.find(262))
      Ops::Snapshot.write!(SeasonBoard::Snapshot.key_for(242), { 'season_id' => 242, 'rows' => [{ 'fin_event_id' => '150999' }] },
                           source: SeasonBoard::Snapshot::SOURCE)
      get(sources_results_path(season_id: season.id))
      row = row_for(fin_source.basename.to_s)
      expect(row.at_css("form[action='#{sources_prepare_path}'] input[name='path']")['value']).to eq('results.new/242/2025-11-08-Trofeo.json')
      badge = row.css('a.badge, .badge').find { |node| node.text.include?('150091') }
      expect(badge.text.strip).to eq('FIN 150091')
      expect(badge['title']).to eq(I18n.t('sources.results.badges.pair_row'))
      expect(row.at_css("a[href='#{season_board_path(year: SeasonBoard::YearPairs.year_of(season))}']")).to be_present
    end

    it 'shows the Sources item active in the sidebar and Import > Sources > Results as breadcrumbs' do
      get(sources_results_path(season_id: season.id))
      expect(html.css('.app-sidebar a.nav-link.active').pluck('href')).to eq(['/sources/results'])
      expect(html.css('.breadcrumb .breadcrumb-item').map { |crumb| crumb.text.strip }).to include(I18n.t('sources.nav'), I18n.t('sources.tabs.results'))
    end

    it 'remembers the chosen season (ops setting) and falls back to it' do
      get(sources_results_path(season_id: season.id))
      expect(Ops::Setting.fetch(Sources::SEASON_SETTING_KEY)).to eq(242)
      get(sources_results_path)
      expect(html.at_css('#sources-season-select option[selected]')['value']).to eq('242')
      get(sources_results_path(season_id: 99_999_999))
      expect(html.at_css('#sources-season-select option[selected]')['value']).to eq('242')
    end

    it 'says so when the season has no pending source' do
      get(sources_results_path(season_id: 252))
      expect(html.at_css('#sources-results-table-empty')).to be_present
    end
  end

  describe 'POST /sources/prepare' do
    before(:each) { allow(SeasonBoard::Scheduler).to receive(:prepare!).and_return(instance_double(Ops::PipelineRun)) }

    it 'queues the phase 10 prepare of a non-FIN source (operator origin, phases 1-5) and comes back' do
      post(sources_prepare_path, params: { path: 'results.new/242/2025-06-24-Riccione-lt4.json', season_id: 242 })
      expect(SeasonBoard::Scheduler).to have_received(:prepare!)
        .with(season_id: 242, source_path: microplus.to_s, origin: :operator, up_to: 5)
      expect(response).to redirect_to(sources_results_path(season_id: 242, focus: '2025-06-24-Riccione-lt4.json'))
      expect(flash[:notice]).to eq(I18n.t('sources.results.prepare.queued', name: microplus.basename))
    end

    it 'refuses a FIN source of the board season (prepared from the Season board)' do
      allow(SeasonBoard::Builder).to receive(:latest_season).and_return(season)
      post(sources_prepare_path, params: { path: 'results.new/242/2025-11-08-Trofeo.json', season_id: 242 })
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
      expect(flash[:warning]).to eq(I18n.t('sources.results.prepare.fin_source'))
    end

    it 'queues the prepare of a FIN source whose FIN id is on no board row (the board off-board list, 0.10.103)' do
      allow(SeasonBoard::Builder).to receive(:latest_season).and_return(season)
      Ops::Snapshot.write!(SeasonBoard::Snapshot.key_for(242), { 'season_id' => 242, 'rows' => [{ 'fin_event_id' => '150999' }] },
                           source: SeasonBoard::Snapshot::SOURCE)
      post(sources_prepare_path, params: { path: 'results.new/242/2025-11-08-Trofeo.json', season_id: 242 })
      expect(SeasonBoard::Scheduler).to have_received(:prepare!)
      Ops::Snapshot.write!(SeasonBoard::Snapshot.key_for(242), { 'season_id' => 242, 'rows' => [{ 'fin_event_id' => '150091' }] },
                           source: SeasonBoard::Snapshot::SOURCE)
      post(sources_prepare_path, params: { path: 'results.new/242/2025-11-08-Trofeo.json', season_id: 242 })
      expect(SeasonBoard::Scheduler).to have_received(:prepare!).once
    end

    # (0.20.48) the rows of the other seasons of a year pair are prepared from the Season board through this endpoint
    it 'prepares a FIN source of a season the board does not show' do
      allow(SeasonBoard::Builder).to receive(:latest_season).and_return(GogglesDb::Season.find(262))
      post(sources_prepare_path, params: { path: 'results.new/242/2025-11-08-Trofeo.json', season_id: 242 })
      expect(SeasonBoard::Scheduler).to have_received(:prepare!).with(season_id: 242, source_path: fin_source.to_s, origin: :operator, up_to: 5)
    end

    it 'returns to the season board when asked, and only there', :aggregate_failures do
      post(sources_prepare_path, params: { path: 'results.new/242/2025-06-24-Riccione-lt4.json', season_id: 242, return_to: 'season_board' })
      # (0.20.49) the board on the year pair of the source's season
      expect(response).to redirect_to(season_board_path(year: SeasonBoard::YearPairs.year_of(season)))
      expect(flash[:notice]).to eq(I18n.t('sources.results.prepare.queued', name: microplus.basename))
      post(sources_prepare_path, params: { path: 'results.new/242/2025-06-24-Riccione-lt4.json', season_id: 242, return_to: 'https://evil.example' })
      expect(response).to redirect_to(sources_results_path(season_id: 242, focus: '2025-06-24-Riccione-lt4.json'))
    end

    # (0.20.49) a Prepare from a board row of another season is not a choice of the Sources season
    it 'leaves the Sources season as it was on a Prepare from the board, and remembers it on one from Sources', :aggregate_failures do
      post(sources_prepare_path, params: { path: 'results.new/242/2025-06-24-Riccione-lt4.json', season_id: 242, return_to: 'season_board' })
      expect(Sources::SeasonSelection.stored).to be_nil
      post(sources_prepare_path, params: { path: 'results.new/242/2025-06-24-Riccione-lt4.json', season_id: 242 })
      expect(Sources::SeasonSelection.stored).to eq(242)
    end

    it 'goes back to the board after a path refused on a Prepare from the board', :aggregate_failures do
      post(sources_prepare_path, params: { path: '../../../etc/passwd', season_id: 242, return_to: 'season_board' })
      expect(response).to redirect_to(season_board_path(year: SeasonBoard::YearPairs.year_of(season)))
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.missing'))
    end

    it 'refuses a path outside the season results folder or the data root' do
      other = write_data('calendar.new/242/x.json', '{}')
      post(sources_prepare_path, params: { path: other.to_s, season_id: 242 })
      expect(flash[:warning]).to eq(I18n.t('sources.results.prepare.not_a_source'))
      post(sources_prepare_path, params: { path: '../../../etc/passwd', season_id: 242 })
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.missing'))
      outside = sources_base_dir.join('outside.json')
      File.write(outside, '{}')
      post(sources_prepare_path, params: { path: outside.to_s, season_id: 242 })
      expect(flash[:warning]).to eq(I18n.t('sources.files.refused.outside'))
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
    end

    it 'tells when the scheduler refuses (already prepared, commit pending or no ops DB)' do
      allow(SeasonBoard::Scheduler).to receive(:prepare!).and_return(false)
      post(sources_prepare_path, params: { path: 'results.new/242/2025-06-24-Riccione-lt4.json', season_id: 242 })
      expect(flash[:warning]).to eq(I18n.t('sources.results.prepare.refused', name: microplus.basename))
    end
  end

  # 0.10.99: a non-FIN source has no board activity entry: its queued run is what says "queued".
  it 'shows a disabled "Preparation queued" instead of Prepare / Retry while the prepare of a non-FIN source is queued' do
    source = FactoryBot.create(:ops_pipeline_source, season_id: 242, base: '2025-06-24-Riccione', source_path: microplus.to_s)
    FactoryBot.create(:ops_pipeline_run, pipeline_source: source, kind: 'prepare', origin: 'operator', status: 'queued', subject_key: source.base)
    get(sources_results_path(season_id: 242))
    row = row_for(microplus.basename.to_s)
    expect(row.at_css("form[action='#{sources_prepare_path}']")).to be_nil
    expect(row.at_css('td:last-child span.disabled[aria-disabled="true"]').text).to include(I18n.t('season_board.activity.prepare_queued'))

    source.update!(stage: 'failed')
    get(sources_results_path(season_id: 242))
    row = row_for(microplus.basename.to_s)
    expect(row.at_css("form[action='#{sources_prepare_path}']")).to be_nil
    expect(row.text).to include(I18n.t('season_board.activity.prepare_queued'))
  end

  # (0.20.39, D5 M6; final review) the pipeline state goes on the source the board's rule chooses (SeasonBoard::SourceChoices)
  it 'shows the pipeline state of a row on the crawl the rule chooses over a PDF read with errors', :aggregate_failures do
    results = [{ 'eventCode' => '50SL', 'results' => [{ 'timing' => '30.00' }] }]
    crawl = write_data('results.new/242/ficr-lt4.json', { '_meta' => { 'fin_event_id' => '150091' }, 'layoutType' => 4,
                                                          'meetingURL' => 'https://nuoto.ficr.it/#/NUO/x', 'events' => results }.to_json)
    pdf_lt4 = write_data('results.new/242/m-res-lt4.json', { '_meta' => { 'source' => 'pdf_profile' }, 'layoutType' => 4, 'meetingURL' => fin_url,
                                                             'events' => results }.to_json)
    pdf = write_data('pdfs/242/m-res.pdf', '%PDF')
    write_data('pdfs/242/downloads.json', { 'version' => 1, 'files' => { 'm-res.pdf' => { 'meetingURL' => fin_url } } }.to_json)
    PdfResults::ScanState.start!(pdf.to_s, {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(pdf.to_s, PdfResults::Extraction::Result.new(status: :ok, message: 'm', lt4_path: nil, profile_id: 'fin',
                                                                                          report: { 'errors' => 3 }))
    { 'ficr' => crawl, 'm-res' => pdf_lt4 }.each do |base, path|
      source = FactoryBot.create(:ops_pipeline_source, season_id: 242, base:, source_path: path.to_s)
      FactoryBot.create(:ops_pipeline_run, pipeline_source: source, kind: 'prepare', origin: 'operator', status: 'queued', subject_key: base)
    end

    get(sources_results_path(season_id: 242))
    expect(row_for('ficr-lt4.json').text).to include(I18n.t('season_board.activity.prepare_queued'))
    expect(row_for('m-res-lt4.json').text).not_to include(I18n.t('season_board.activity.prepare_queued'))
  end

  it 'shows the pipeline state of a prepared non-FIN source with its next step' do
    source = FactoryBot.create(:ops_pipeline_source, season_id: 242, base: '2025-06-24-Riccione', source_path: microplus.to_s,
                                                     stage: 'needs_review', review_phase: 2, review_count: 3)
    (1..5).each { |phase| FactoryBot.create(:ops_phase_verdict, pipeline_source: source, phase:, checked_at: 1.minute.from_now) }
    get(sources_results_path(season_id: 242))
    row = row_for(microplus.basename.to_s)
    expect(row.text).to include(SeasonBoard::StateText.label(:needs_review, step: 2, count: 3))
    expect(row.at_css('td:last-child a.btn').text).to include(I18n.t('sources.results.actions.review', step: 2))
  end
end
