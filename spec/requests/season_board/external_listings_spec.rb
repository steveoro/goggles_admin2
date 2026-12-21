# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Season board external listings' do
  include AdminSignInHelpers
  include ActiveJob::TestHelper
  include ActiveSupport::Testing::TimeHelpers

  let(:season) { Struct.new(:id, :begin_date, :end_date).new(262, Date.new(2026, 9, 1), Date.new(2027, 8, 31)) }
  let(:row) { Struct.new(:fin_event_id, :state, :first_date, :name).new('150645', :structure_committed, Date.new(2026, 11, 22), 'Campionato Indoor') }
  let(:summary) { instance_double(SeasonBoard::Snapshot::Summary, rows: [row]) }

  before(:each) do
    allow(SeasonBoard::Builder).to receive(:latest_season).and_return(season)
    allow(SeasonBoard::Snapshot).to receive(:fetch).and_return(summary)
    allow(SeasonBoard::ActivityLog).to receive(:new).and_return(instance_double(SeasonBoard::ActivityLog, busy?: false, queue!: true))
    travel_to(Time.zone.local(2026, 12, 19, 10))
  end

  context 'with an unlogged user' do
    it 'changes nothing and redirects to the login page' do
      listing = external_listing!(verdict: 'probable')
      post(season_board_external_confirm_path(listing), params: { fin_event_id: '150645' })
      expect(response).to redirect_to(new_user_session_path)
      expect(listing.reload.status).to eq('new')
    end
  end

  context 'with a logged-in user' do
    let(:user) { prepare_admin_user }

    before(:each) { sign_in_admin(user) }

    describe 'POST confirm' do
      it 'confirms a doubtful listing for one of its candidate rows, recording who and an event' do
        listing = external_listing!(verdict: 'ambiguous', fin_event_id: nil, candidates: %w[150645 150646])
        post(season_board_external_confirm_path(listing), params: { fin_event_id: '150646' })

        expect(listing.reload).to have_attributes(status: 'confirmed', fin_event_id: '150646', decided_by: user.id, decided_at: Time.current)
        expect(Ops::Event.order(:id).last).to have_attributes(kind: 'external_watch.confirmed', subject_key: listing.id.to_s, actor: 'operator')
        expect(flash[:notice]).to be_present
      end

      it 'refuses a row that is not a candidate of the listing, or a listing already decided' do
        listing = external_listing!(verdict: 'probable')
        post(season_board_external_confirm_path(listing), params: { fin_event_id: '999' })
        expect(listing.reload.status).to eq('new')
        listing.update!(status: 'dismissed')
        post(season_board_external_confirm_path(listing), params: { fin_event_id: '150645' })
        expect(listing.reload.status).to eq('dismissed')
        expect(flash[:warning]).to be_present
      end
    end

    describe 'POST dismiss' do
      it 'dismisses the listing (never shown nor re-matched again), recording an event' do
        listing = external_listing!(verdict: 'probable')
        post(season_board_external_dismiss_path(listing))

        expect(listing.reload).to have_attributes(status: 'dismissed', decided_by: user.id)
        expect(Ops::Event.order(:id).last).to have_attributes(kind: 'external_watch.dismissed', subject_key: listing.id.to_s)
      end

      # (final review of 0.20.34: "Not this one" on one candidate row's question must not drop the listing)
      it 'drops only the row answered of an ambiguous listing, and the listing once no candidate is left' do
        listing = external_listing!(verdict: 'ambiguous', fin_event_id: nil, candidates: %w[150645 150646])
        post(season_board_external_dismiss_path(listing), params: { fin_event_id: '150646' })
        expect(listing.reload).to have_attributes(status: 'new', candidates: ['150645'])

        post(season_board_external_dismiss_path(listing), params: { fin_event_id: '150645' })
        expect(listing.reload).to have_attributes(status: 'dismissed')
      end
    end

    describe 'POST crawl' do
      it "queues the crawl of a sure listing on its site's crawl kind, linked to the row's FIN event, and goes back to the row" do
        listing = external_listing!(external_id: '2026/22/2000')

        expect { post(season_board_external_crawl_path(listing)) }
          .to have_enqueued_job(SourceCrawlJob).with(hash_including(kind: 'ficr', url: listing.url, fin_event_id: '150645', season_id: 262,
                                                                    origin: 'operator'))
        expect(response).to redirect_to(season_board_path(pair: 'current', anchor: 'season-board-row-150645'))
      end

      # (0.20.39 deferred, E2) an invalid request is not "already queued or running"
      it "says why a crawl request is invalid (a URL its site's kind refuses), never that it is already queued", :aggregate_failures do
        listing = external_listing!(external_id: '2026/22/2000', url: 'https://example.org/not-a-ficr-page')

        expect { post(season_board_external_crawl_path(listing)) }.not_to have_enqueued_job(SourceCrawlJob)
        expect(flash[:warning]).to eq(I18n.t('season_board.external_watch.flash.crawl_invalid', name: listing.title,
                                                                                                problems: I18n.t('sources.crawl.errors.invalid_url_ficr')))
        expect(flash[:warning]).not_to eq(I18n.t('season_board.external_watch.flash.crawl_busy', name: listing.title))
      end

      it 'refuses a doubtful listing, a meeting not started yet, or a row that has results' do
        doubtful = external_listing!(external_id: '1', verdict: 'probable')
        future = external_listing!(external_id: '2', first_date: Date.new(2027, 1, 10))
        listing = external_listing!(external_id: '3')

        expect { post(season_board_external_crawl_path(doubtful)) }.not_to have_enqueued_job(SourceCrawlJob)
        expect { post(season_board_external_crawl_path(future)) }.not_to have_enqueued_job(SourceCrawlJob)
        row.state = :committed_with_results
        expect { post(season_board_external_crawl_path(listing)) }.not_to have_enqueued_job(SourceCrawlJob)
        expect(flash[:warning]).to be_present
      end
    end

    it 'answers 404 for an unknown listing' do
      post(season_board_external_dismiss_path(id: 0))
      expect(response).to have_http_status(:not_found)
    end
  end
end
