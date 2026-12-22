# frozen_string_literal: true

require 'rails_helper'

# (0.20.53) The board's "Prepare all" button, scoped to the year pair shown: on a past pair it queues the catch-up pass
# of its seasons (SeasonBoardCatchUpJob); on the current pair also today's planner pass of the board season (while
# auto_prepare is on). Nothing here commits or pushes.
RSpec.describe 'Season board catch-up' do
  include AdminSignInHelpers
  include ActiveSupport::Testing::TimeHelpers

  # (the factory seasons are in 2031-2035, clear of the real ones: the clock runs in 2036; a season starting in October
  # belongs to the championship year of its first year)
  around(:each) { |example| travel_to(Time.zone.local(2036, 1, 10, 12)) { I18n.with_locale(:en) { example.run } } }

  def season_of(code, from, to)
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date: Date.parse(from), end_date: Date.parse(to))
  end

  def plan(prepares: 0)
    item = SeasonBoard::CatchUp::Item.new(season_id: past.id, path: '/d/x.json', base: 'x', date: nil, name: 'x')
    SeasonBoard::CatchUp::Plan.new(pdfs: [], prepares: Array.new(prepares, item), next_up: nil, holder: nil, holder_staged: false, staging_wait: 0,
                                   counts: { to_prepare: prepares, pdfs: 0 }, skipped: {})
  end

  let!(:board_season) { season_of('MASFIN', '2034-10-01', '2035-09-30') }
  let!(:len) { season_of('MASLEN', '2035-02-20', '2035-03-02') }
  let!(:past) { season_of('MASFIN', '2032-10-01', '2033-09-30') }
  let(:catch_up) { instance_double(SeasonBoard::CatchUp, plan: plan(prepares: 2)) }

  before(:each) do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(board_season)
    allow(SeasonBoard::CatchUp).to receive(:new).and_return(catch_up)
    sign_in_admin(prepare_admin_user)
  end

  it 'queues the catch-up pass of a past pair and returns to that pair' do
    expect { post(season_board_catch_up_path, params: { year: 2032 }) }
      .to have_enqueued_job(SeasonBoardCatchUpJob).with(year: 2032).and(not_have_enqueued_job(PipelinePlannerJob))
    expect(response).to redirect_to(season_board_path(year: 2032))
    expect(flash[:info]).to eq(I18n.t('season_board.catch_up.flash.queued'))
    expect(SeasonBoard::CatchUp).to have_received(:new).with(seasons: [past], board_season:, board_counts: {})
    expect(SeasonBoard::CatchUp::State.queued?(2032)).to be(true)
  end

  # (0.20.53 final review M2) the click returns at once: the board season's rows in progress come from its stored summary
  it 'reads the board season counts from its stored summary, never building the board' do
    allow(SeasonBoard::Snapshot).to receive(:read).and_call_original
    allow(SeasonBoard::Snapshot).to receive(:fetch)
    post(season_board_catch_up_path, params: { year: 2032 })
    expect(SeasonBoard::CatchUp).to have_received(:new).with(hash_including(board_counts: {}))
    expect(SeasonBoard::Snapshot).not_to have_received(:fetch)
  end

  it 'queues nothing twice while the pass of the pair is queued' do
    post(season_board_catch_up_path, params: { year: 2032 })
    expect { post(season_board_catch_up_path, params: { year: 2032 }) }.not_to have_enqueued_job(SeasonBoardCatchUpJob)
    expect(flash[:warning]).to eq(I18n.t('season_board.catch_up.flash.pass_queued'))
  end

  it 'on the current pair queues the planner pass too while auto_prepare is on' do
    expect { post(season_board_catch_up_path, params: { year: 2034 }) }
      .to have_enqueued_job(PipelinePlannerJob).with(trigger: 'board').and(have_enqueued_job(SeasonBoardCatchUpJob).with(year: 2034))
    expect(SeasonBoard::CatchUp).to have_received(:new).with(seasons: [len], board_season:, board_counts: {})
    expect(response).to redirect_to(season_board_path(year: 2034))
  end

  it 'queues no planner pass on the current pair with auto_prepare off' do
    DataFix::Automation.store!(:auto_prepare, false)
    expect { post(season_board_catch_up_path, params: { year: 2034 }) }
      .to have_enqueued_job(SeasonBoardCatchUpJob).and(not_have_enqueued_job(PipelinePlannerJob))
  end

  it 'queues nothing when neither part has work' do
    DataFix::Automation.store!(:auto_prepare, false)
    allow(catch_up).to receive(:plan).and_return(plan)
    expect { post(season_board_catch_up_path, params: { year: 2032 }) }.not_to have_enqueued_job
    expect(flash[:warning]).to eq(I18n.t('season_board.catch_up.flash.nothing_to_do'))
  end

  it 'refuses without the ops DB' do
    allow(Ops).to receive(:available?).and_return(false)
    expect { post(season_board_catch_up_path, params: { year: 2032 }) }.not_to have_enqueued_job
    expect(flash[:warning]).to eq(I18n.t('season_board.catch_up.flash.ops_unavailable'))
  end

  it 'answers an unknown year with the current pair' do
    expect { post(season_board_catch_up_path, params: { year: 1990 }) }.not_to have_enqueued_job(SeasonBoardCatchUpJob)
    expect(response).to redirect_to(season_board_path)
  end

  describe 'the board page' do
    let(:data_dir) { Dir.mktmpdir('season-board-catch-up') }
    let(:result) do
      SeasonBoard::Builder::Result.new(season: board_season, rows: [], orphans: [], unmatched_sources: [], snapshot_checked_at: Time.zone.now,
                                       warnings: [], active_activities: [])
    end

    before(:each) do
      allow(SeasonBoard::Builder).to receive(:new).and_return(instance_double(SeasonBoard::Builder, call: result))
      allow(SeasonBoard::DiskIndex).to receive(:default_data_dir).and_return(Pathname.new(data_dir))
    end

    after(:each) { FileUtils.rm_rf(data_dir) }

    def page = response.parsed_body

    it 'shows the button of a past pair, with its counts and the year of the pair' do
      get(season_board_path(year: 2032, locale: 'en'))
      form = page.at_css('#season-board-prepare-all form[action="/season_board/catch_up"]')
      expect(form.at_css('input[name="year"]')['value']).to eq('2032')
      expect(form.at_css('button')['disabled']).to be_nil
      expect(form.text).to include('2 to prepare')
    end

    it 'shows the summary of the pair under its seasons' do
      allow(catch_up).to receive(:plan).and_return(plan.with(staging_wait: 3, counts: { to_prepare: 0, pdfs: 0, ready_to_commit: 1, needs_review: 2,
                                                                                        awaiting_turn: 4, collisions: 0, already_imported: 1 }))
      get(season_board_path(year: 2032, locale: 'en'))
      summary = page.at_css('#season-board-catch-up-summary').text.squish
      expect(summary).to include('1 ready to commit', '2 need review', '4 ready up to step 4', '1 already in the DB',
                                 'staging waits: 3 sources of the current season in progress')
    end
  end
end
