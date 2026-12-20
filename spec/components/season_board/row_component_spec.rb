# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SeasonBoard::RowComponent, type: :component do
  include ActiveSupport::Testing::TimeHelpers

  around(:each) do |example|
    I18n.with_locale(:en) { travel_to(Time.zone.local(2026, 11, 8, 9, 30)) { example.run } }
  end

  def build_row(overrides = {})
    defaults = {
      fin_event_id: '150091', key: 'k', date_text: '08/11', first_date: Date.new(2026, 11, 8), last_date: Date.new(2026, 11, 8),
      year: '2026', name: 'Trofeo Test', place: 'Roma', url: 'https://www.federnuoto.it/#/risultati/150091:trofeo-test', info: nil,
      calendar_id: nil, meeting_id: nil, meeting_description: nil, meeting_header_date: nil, mir_count: 0, mrr_count: 0,
      results_acquired: false, state: :link_not_crawled, state_detail: {}, next_action: nil,
      activity: { crawl: nil, extract: nil }, busy: false, flags: [], calendar: nil, disk_entry: nil
    }
    SeasonBoard::Row.new(**defaults, **overrides)
  end

  def action(kind, **params)
    SeasonBoard::NextAction.new(kind:, params: { fin_event_id: '150091' }.merge(params))
  end

  def entry(kind: :crawl, status: :queued, origin: :auto, **attrs)
    SeasonBoard::ActivityLog::Entry.new(
      fin_event_id: '150091', kind:, origin:, status:, queued_at: Time.zone.local(2026, 11, 8, 9, 5), started_at: nil,
      finished_at: nil, url: nil, message: nil, **attrs
    )
  end

  def orphan(id)
    SeasonBoard::DbIndex::CalendarInfo.new(
      id:, fin_event_id: nil, meeting_id: nil, meeting_code: "code-#{id}", meeting_name: "Orphan #{id}", meeting_place: nil,
      scheduled_date: Date.new(2026, 11, 8), year: 2026, month: 11, cancelled: false, results_link: nil, meeting: nil
    )
  end

  def render_row(row, orphans: [])
    render_inline(described_class.new(row:, orphans:, csrf_token: 'tok123'))
  end

  describe 'columns' do
    subject(:page) do
      render_row(build_row(meeting_id: 77, meeting_description: 'Local desc', mir_count: 12, mrr_count: 3,
                           calendar_id: 5, state: :structure_committed, flags: %i[pushed busy]))
    end

    it 'links the meeting name to the FIN URL' do
      expect(page.css('td a').first['href']).to eq('https://www.federnuoto.it/#/risultati/150091:trofeo-test')
    end

    it 'shows the local meeting with the MIR/MRR badges' do
      expect(page.text).to include('#77', 'Local desc', 'MIR 12', 'MRR 3')
    end

    it 'shows the state badge & the flags (except busy) with tooltips' do
      expect(page.css('span.badge').map(&:text).join).to include('Structure committed', 'pushed')
      expect(page.css('[data-flag="pushed"]').first['title']).to be_present
      expect(page.css('[data-flag="busy"]')).to be_empty
    end
  end

  it 'renders :possible_unlinked_meeting as a warning badge' do
    page = render_row(build_row(next_action: action(:crawl), flags: [:possible_unlinked_meeting]))
    badge = page.css('[data-flag="possible_unlinked_meeting"]').first
    expect(badge['class']).to include('text-bg-warning')
    expect(badge.text.strip).to eq('a local meeting on this date is not linked yet')
    expect(badge['title']).to be_present
  end

  # 0.10.102
  it "names the date of the FIN 'Eventi' calendar in the :link_adopted tooltip" do
    link = SeasonBoard::CalendarIndex::Link.new(url: 'https://www.federnuoto.it/#/risultati/150091:x', fin_event_id: '150091', name: 'X',
                                                calendar_date: Date.new(2026, 11, 25), file_name: '20261125-262-2-FIN-calendar.csv')
    page = render_row(build_row(next_action: action(:crawl), flags: [:link_adopted], adopted_link: link))
    badge = page.css('[data-flag="link_adopted"]').first
    expect(badge.text.strip).to eq('link from the Eventi calendar')
    expect(badge['title']).to include('"Eventi" calendar of 25/11/2026')
  end

  describe 'actions' do
    it 'posts the FIN id only, with the token, for :crawl' do
      page = render_row(build_row(next_action: action(:crawl, url: 'https://x')))
      form = page.css('form').first
      expect(form['action']).to eq('/season_board/crawl')
      expect(form.css('input[name=fin_event_id]').first['value']).to eq('150091')
      expect(form.css('input[name=authenticity_token]').first['value']).to eq('tok123')
      expect(form.css('input[name=url]')).to be_empty
    end

    it 'posts to the crawl action for :check_results' do
      page = render_row(build_row(state: :structure_committed, next_action: action(:check_results)))
      expect(page.css('form').first['action']).to eq('/season_board/crawl')
      expect(page.text).to include('Check for results')
    end

    it 'posts to the extract action for :extract_manifest' do
      page = render_row(build_row(next_action: action(:extract_manifest, pdf_path: '/x.pdf')))
      expect(page.css('form').first['action']).to eq('/season_board/extract')
    end

    it 'links the Phase 1 Data-Fix step for the review actions' do
      %i[review_results review_structure review_header].each do |kind|
        page = render_row(build_row(next_action: action(kind, file_path: '/data/res.json')))
        expect(page.css('a.btn').first['href']).to eq('/data_fix/review_sessions?file_path=%2Fdata%2Fres.json&phase_v2=1')
      end
    end

    it 'maps the phase of :resume_review to the matching Data-Fix step' do
      {
        1 => '/data_fix/review_sessions?file_path=%2Fa.json&phase_v2=1', 2 => '/data_fix/review_teams?file_path=%2Fa.json&phase2_v2=1',
        3 => '/data_fix/review_swimmers?file_path=%2Fa.json&phase3_v2=1', 4 => '/data_fix/review_events?file_path=%2Fa.json&phase4_v2=1',
        5 => '/data_fix/review_results?file_path=%2Fa.json&phase5_v2=1'
      }.each do |phase, href|
        page = render_row(build_row(state: :in_review, state_detail: { phase: }, next_action: action(:resume_review, file_path: '/a.json', phase:)))
        expect(page.css('a.btn').first['href']).to eq(href)
        expect(page.text).to include("Resume step #{phase}", "In review (step #{phase})")
      end
    end

    it 'links the Outbox focused on the row script for :push' do
      page = render_row(build_row(state: :sql_pending, next_action: action(:push, sql_path: '/x.sql', sql_paths: ['/x.sql'])))
      expect(page.css('a.btn').first['href']).to eq('/outbox?focus=x.sql')
    end

    it 'focuses the script file name, for absolute and relative script paths' do
      ['/home/x/goggles_admin2/crawler/data/results.new/242/0001-a-lt4.sql', 'crawler/data/results.new/242/0001-a-lt4.sql',
       'data/results.new/242/0001-a-lt4.sql'].each do |sql_path|
        page = render_row(build_row(state: :sql_pending, next_action: action(:push, sql_path:, sql_paths: [sql_path])))
        expect(page.css('a.btn').first['href']).to eq('/outbox?focus=0001-a-lt4.sql')
      end
    end

    it 'renders the inline link form with the orphans for :link' do
      page = render_row(build_row(state: :archived_unlinked, next_action: action(:link, bases: ['a'])), orphans: [orphan(9), orphan(10)])
      form = page.css('form').first
      expect(form['action']).to eq('/season_board/link')
      expect(form['class']).to include('d-flex', 'flex-nowrap')
      expect(form.at_css('select')['style']).to include('min-width: 0')
      expect(form.css('option').map(&:text)).to include('Select a calendar row...', '9 - code-9 - 2026-11-08 - Orphan 9')
      expect(page.css('details')).to be_empty
    end

    it 'renders a muted note instead of an empty select for :link without link candidates' do
      page = render_row(build_row(state: :archived_unlinked, next_action: action(:link, bases: ['a'])))
      expect(page.css('form, select')).to be_empty
      expect(page.css('small.text-body-secondary').map(&:text)).to include('no unlinked calendar to link to')
    end

    it 'offers the secondary link control only to unmatched rows when orphans exist' do
      row = build_row(next_action: action(:crawl))
      form = render_row(row, orphans: [orphan(9)]).at_css('details form[action="/season_board/link"]')
      expect(form['class']).to include('d-flex', 'flex-nowrap')
      expect(form.at_css('select')['style']).to include('min-width: 0')
      expect(render_row(row).css('details')).to be_empty
      expect(render_row(build_row(calendar_id: 5, next_action: action(:crawl)), orphans: [orphan(9)]).css('details')).to be_empty
    end

    it 'renders no control for rows without next action' do
      page = render_row(build_row(state: :cancelled))
      expect(page.css('form, a.btn, button')).to be_empty
    end

    it 'disables the action while the row is busy' do
      row = build_row(busy: true, next_action: action(:crawl),
                      activity: { crawl: entry(status: :running, origin: :auto, started_at: Time.zone.local(2026, 11, 8, 9, 10)), extract: nil })
      page = render_row(row)
      expect(page.css('form')).to be_empty
      expect(page.css('button[disabled]')).not_to be_empty
    end

    # 0.10.99: "Riprendi passo N" stayed disabled while a prepare was merely queued (the Data-Fix pages refuse edits only
    # while a job holds the source lease).
    describe 'link actions of a busy row' do
      def needs_review_row(**overrides)
        build_row(state: :needs_review, state_detail: { step: 2, count: 1 }, busy: true,
                  next_action: action(:resume_review, file_path: '/a.json', phase: 2, filter_state: 'review'),
                  activity: { crawl: nil, extract: nil, prepare: entry(kind: :prepare, status: :queued) }, **overrides)
      end

      it 'keeps the review link enabled while a prepare is only queued, saying so in its tooltip' do
        page = render_row(needs_review_row)
        link = page.at_css('a.btn')
        expect(link['href']).to start_with('/data_fix/review_teams?').and include('filter_state=review')
        expect(link.text).to eq('Resume step 2')
        expect(link['title']).to eq(I18n.t('season_board.actions.queued_link_tooltip'))
        expect(page.css('button[disabled]')).to be_empty
        expect(page.text).to include('Preparation queued')
      end

      it 'keeps the commit link enabled while busy, and both disabled while the row is locked' do
        commit = build_row(state: :ready_to_commit, busy: true, next_action: action(:commit, file_path: '/a.json'))
        expect(render_row(commit).at_css('a.btn')['href']).to start_with('/data_fix/commit_summary?')

        [needs_review_row(locked: true), commit.with(locked: true)].each do |row|
          page = render_row(row)
          expect(page.css('a.btn')).to be_empty
          button = page.at_css('button[disabled]')
          expect(button['data-row-lock']).to eq('locked')
          expect(button['title']).to eq(I18n.t('season_board.actions.locked_tooltip'))
        end
      end

      it 'keeps the POST actions disabled while busy (the busy tooltip)' do
        page = render_row(build_row(state: :prepare_failed, busy: true, next_action: action(:prepare, file_path: '/a.json')))
        expect(page.css('form')).to be_empty
        expect(page.at_css('button[disabled]')).to have_attributes(text: include('Retry'))
        expect(page.at_css('button[disabled]')['data-row-lock']).to eq('busy')
      end
    end
  end

  # 0.20.8: the results re-check (SeasonBoard::ResultsCheck)
  describe '"Check for results"' do
    let(:past_review) do
      build_row(first_date: Date.new(2026, 11, 1), last_date: Date.new(2026, 11, 2), state: :ready_to_commit,
                next_action: action(:commit))
    end

    def check_buttons(page) = page.css('form[action="/season_board/crawl"] button[data-board-action="check_results"]')

    it 'is offered next to the primary action of a past meeting still without results' do
      page = render_row(past_review)
      expect(check_buttons(page).size).to eq(1)
      expect(page.css('form[action="/season_board/crawl"] input[name=fin_event_id]').first['value']).to eq('150091')
    end

    it 'is not offered for a busy row, a future meeting, results in the DB, or when the primary action already crawls' do
      expect(check_buttons(render_row(past_review.with(busy: true, flags: [:busy])))).to be_empty
      expect(check_buttons(render_row(past_review.with(last_date: Date.new(2026, 11, 9))))).to be_empty
      expect(check_buttons(render_row(past_review.with(meeting_id: 7, mir_count: 3)))).to be_empty
      committed = past_review.with(state: :structure_committed, next_action: action(:check_results))
      expect(check_buttons(render_row(committed))).to be_empty
      expect(render_row(committed).css('form[action="/season_board/crawl"]').size).to eq(1)
    end
  end

  # 0.20.9: SeasonBoard::ResultsHandover
  describe '"Switch to the results"' do
    let(:arrived) { build_row(state: :ready_to_commit, next_action: action(:commit), flags: [:results_arrived]) }

    def switch_buttons(page) = page.css('form[action="/season_board/handover"] button[data-board-action="switch_to_results"]')

    it 'is offered, with a confirmation, on a row flagged :results_arrived (a warning badge)' do
      page = render_row(arrived)
      expect(switch_buttons(page).size).to eq(1)
      expect(page.at_css('form[action="/season_board/handover"]')['data-turbo-confirm']).to be_present
      expect(page.at_css('[data-flag="results_arrived"]')['class']).to include('text-bg-warning')
    end

    it 'is not offered on a busy or locked row, nor without the flag' do
      expect(switch_buttons(render_row(arrived.with(busy: true)))).to be_empty
      expect(switch_buttons(render_row(arrived.with(locked: true)))).to be_empty
      expect(switch_buttons(render_row(arrived.with(flags: [])))).to be_empty
    end

    it 'reads "Switch to the PDF" on a row flagged :pdf_turned_good (0.20.31: the PDF reads well, the crawl is in review)' do
      page = render_row(arrived.with(flags: [:pdf_turned_good]))
      expect(switch_buttons(page).sole.text).to include(I18n.t('season_board.actions.switch_to_pdf'))
      expect(page.at_css('form[action="/season_board/handover"]')['data-turbo-confirm']).to eq(I18n.t('season_board.actions.switch_to_pdf_confirm'))
      expect(page.at_css('[data-flag="pdf_turned_good"]')['class']).to include('text-bg-warning')
    end
  end

  describe 'external listings (0.20.33)' do
    # (the clock of this spec: 2026-11-08)
    let(:open_row) { build_row(fin_event_id: '150645', state: :structure_committed, first_date: Date.new(2026, 11, 1)) }
    let(:ficr) { external_listing!(external_id: '2026/22/2000', first_date: Date.new(2026, 11, 1)) }

    def render_with(row, external)
      render_inline(described_class.new(row:, orphans: [], csrf_token: 'tok123', external:))
    end

    it 'flags a row without results that a FICR listing matches, and offers its crawl (the CSRF token in the form)' do
      page = render_with(open_row, [ficr])
      expect(page.at_css('[data-flag="external_ficr"]').text).to include(I18n.t('season_board.flags.external_ficr'))
      form = page.at_css("form[action='/season_board/external_listings/#{ficr.id}/crawl']")
      expect(form.text).to include(I18n.t('season_board.external_watch.crawl.ficr'))
      expect(form.at_css('input[name=authenticity_token]')['value']).to eq('tok123')
      expect(page.at_css("a[href='#{ficr.url}'][target=_blank]")).to be_present
    end

    it 'shows neither the flag nor the crawl on a row with results, and no crawl before the meeting starts' do
      expect(render_with(open_row.with(state: :committed_with_results), [ficr]).at_css('[data-flag^="external_"]')).to be_nil
      future = external_listing!(external_id: '2026/22/1', first_date: Date.new(2026, 11, 22))
      page = render_with(open_row, [future])
      expect(page.at_css('[data-flag="external_ficr"]')).to be_present
      expect(page.at_css('form[action*="/external_listings/"]')).to be_nil
    end

    it 'disables the crawl while the row is busy' do
      expect(render_with(open_row.with(busy: true), [ficr]).at_css('form[action*="/external_listings/"] button')['disabled']).to be_present
    end
  end

  describe 'activity badges' do
    def activity_text(crawl: nil, extract: nil, busy: false)
      render_row(build_row(busy:, next_action: action(:crawl), activity: { crawl:, extract: })).text
    end

    it 'shows a queued automatic crawl' do
      expect(activity_text(crawl: entry(status: :queued, origin: :auto), busy: true)).to include('Auto-crawl queued')
    end

    it 'shows a queued manual crawl' do
      expect(activity_text(crawl: entry(status: :queued, origin: :manual), busy: true)).to include('Crawl queued')
    end

    it 'shows a running crawl with its origin and start time' do
      running = entry(status: :running, origin: :auto, started_at: Time.zone.local(2026, 11, 8, 9, 10))
      expect(activity_text(crawl: running, busy: true)).to include('Auto-crawling since 09:10')
      manual = entry(status: :running, origin: :manual, started_at: Time.zone.local(2026, 11, 8, 9, 10))
      expect(activity_text(crawl: manual, busy: true)).to include('Crawling since 09:10')
    end

    it 'shows an extraction in progress' do
      expect(activity_text(extract: entry(kind: :extract, status: :queued), busy: true)).to include('Extraction queued')
    end

    it 'shows the failure message with its time' do
      failed = entry(status: :failed, finished_at: Time.zone.local(2026, 11, 8, 10, 0), message: 'timeout after 30 min')
      expect(activity_text(crawl: failed)).to include('Failed 08/11 10:00: timeout after 30 min')
    end

    it 'shows the last success as muted text' do
      done = entry(status: :done, finished_at: Time.zone.local(2026, 11, 8, 10, 0))
      page = render_row(build_row(next_action: action(:crawl), activity: { crawl: done, extract: nil }))
      expect(page.css('.text-body-secondary').map(&:text).join).to include('last crawl OK 08/11 10:00')
    end

    # 0.20.8: what the FIN page gave (SeasonBoard::CrawlOutput::MESSAGES)
    it 'shows what a finished crawl found on the FIN page, the clean-up note left out' do
      done = entry(status: :done, finished_at: Time.zone.local(2026, 11, 8, 10, 0), message: 'result PDF found (redundant crawl output moved to results.backup)')
      page = render_row(build_row(activity: { crawl: done, extract: nil }))
      expect(page.css('.text-body-secondary').map(&:text).join).to include('FIN page checked 08/11 10:00: result PDF found')
      done = entry(status: :done, finished_at: Time.zone.local(2026, 11, 8, 10, 0), message: 'no results yet')
      expect(activity_text(crawl: done)).to include('FIN page checked 08/11 10:00: no results yet')
    end

    it 'shows a stale running crawl as a "seems stuck" warning, keeping the action enabled' do
      stuck = entry(status: :running, origin: :auto, started_at: Time.zone.local(2026, 11, 8, 8, 40))
      expect(stuck).to be_stale
      page = render_row(build_row(next_action: action(:crawl), activity: { crawl: stuck, extract: nil }))
      expect(page.css('span.text-bg-warning').map(&:text).join).to include('Crawl seems stuck since 08:40')
      expect(page.css('form[action="/season_board/crawl"] button[type=submit]')).not_to be_empty
      expect(page.css('button[disabled]')).to be_empty
    end

    it 'shows a stale queued extraction as stuck, with the day when not today' do
      stuck = entry(kind: :extract, status: :queued, queued_at: Time.zone.local(2026, 11, 7, 18, 0))
      expect(stuck).to be_stale
      text = render_row(build_row(next_action: action(:extract_manifest), activity: { crawl: nil, extract: stuck })).text
      expect(text).to include('Extraction seems stuck since 07/11 18:00')
    end

    it 'shows nothing when idle' do
      expect(render_row(build_row).css('td')[5].text.strip).to be_empty
    end
  end
end
