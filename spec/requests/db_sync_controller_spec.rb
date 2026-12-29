# frozen_string_literal: true

require 'rails_helper'

# /db_sync reads only the ops DB rows: every example makes APIProxy raise.
RSpec.describe DbSyncController do
  include AdminSignInHelpers
  include ActiveSupport::Testing::TimeHelpers

  let(:admin_user) { prepare_admin_user }
  let(:api_url) { APIProxy.configured_base_url.to_s.delete_suffix('/') }
  let(:page_body) { response.parsed_body }

  after(:each) { Ops::Database.reset_state! }

  it 'is a redirect to the login path for an unlogged user' do
    get(db_sync_path)
    expect(response).to redirect_to(new_user_session_path)
  end

  context 'with a logged-in user' do
    before(:each) do
      sign_in_admin(admin_user)
      allow(APIProxy).to receive(:call).and_raise('no API call expected')
      allow(APIProxy).to receive(:ping).and_raise('no API call expected')
    end

    it 'shows the last check: verdict, reasons, per-table comparison, remote writes and history' do
      FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url, taken_at: 1.hour.ago)
      red = FactoryBot.create(:ops_db_fingerprint, :red, api_base_url: api_url,
                                                         local: { 'tables' => { 'laps' => { 'count' => 10, 'max_id' => 100 } } },
                                                         remote: { 'tables' => { 'laps' => { 'count' => 12, 'max_id' => 120 } } })
      FactoryBot.create(:ops_remote_write, base_url: api_url, endpoint: 'meeting/77')
      get(db_sync_path)
      expect(response).to have_http_status(:success)
      expect(page_body.at_css('#db-sync-verdict')['data-verdict']).to eq('red')
      expect(page_body.at_css('#db-sync-verdict #drift-indicator')['data-db-fingerprint-id']).to eq(red.id.to_s)
      expect(page_body.at_css('#db-sync-reasons li[data-reason-code="id_collision"]').text).to include('laps', '120')
      laps = page_body.at_css('#db-sync-table-laps')
      expect(laps['class']).to include('table-danger')
      expect(laps.text).to include('100', '120', '-20')
      expect(page_body.at_css('#db-sync-remote-writes').text).to include('meeting/77')
      expect(page_body.css('#db-sync-history tbody tr').size).to eq(2)
    end

    it 'leaves out of the remote-only writes a call whose answer was copied to the local DB' do
      FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url, taken_at: 1.hour.ago)
      FactoryBot.create(:ops_remote_write, base_url: api_url, endpoint: 'meeting/77')
      FactoryBot.create(:ops_remote_write, base_url: api_url, endpoint: 'goggle_cup_manage/107/compute', http_method: 'post',
                                           mirrored_at: Time.current)
      get(db_sync_path)
      section = page_body.at_css('#db-sync-remote-writes')
      expect(section.text).to include('meeting/77')
      expect(section.text).not_to include('goggle_cup_manage')
      expect(section.at_css('h2 .badge').text).to eq('1')
    end

    it 'lists a copied call again once a restore took its local copy away, with the reason' do
      FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url, taken_at: 1.hour.ago)
      FactoryBot.create(:ops_remote_write, base_url: api_url, endpoint: 'goggle_cup_manage/107/compute', http_method: 'post',
                                           created_at: 2.hours.ago, mirrored_at: 2.hours.ago)
      Ops::RemoteWrite.void_mirrors_after!(3.hours.ago)
      get(db_sync_path)
      section = page_body.at_css('#db-sync-remote-writes')
      expect(section.text).to include('goggle_cup_manage/107/compute')
      expect(section.at_css('.badge.text-bg-warning').text).to include(I18n.t('remote_writes.mirror_lost'))
      expect(section.at_css('h2 .badge').text).to eq('1')
    end

    it 'is the Data quality > DB sync page, with "Check now"' do
      get(db_sync_path)
      expect(page_body.at_css('#btn-db-sync-check')).to be_present
      expect(page_body.at_css('.app-sidebar a.nav-link.active[href="/db_sync"]')).to be_present
    end

    it 'shows a past check by id, flagging it as older' do
      old = FactoryBot.create(:ops_db_fingerprint, :amber, api_base_url: api_url, taken_at: 1.hour.ago)
      FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url)
      get(db_sync_path(id: old.id))
      expect(page_body.at_css('#db-sync-verdict')['data-verdict']).to eq('amber')
      expect(page_body.at_css('#db-sync-past-check')).to be_present
    end

    it 'explains a missing capability and the absence of checks' do
      get(db_sync_path)
      expect(page_body.at_css('#db-sync-never')).to be_present
      expect(page_body.at_css('#db-sync-no-capability').text).to eq(I18n.t('db_sync.capability_unknown'))
    end

    it 'renders only the live frame with frame=1' do
      FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url)
      get(db_sync_path(frame: 1))
      expect(response.body).to start_with('<turbo-frame')
      expect(page_body.at_css('turbo-frame#db-sync-frame #db-sync-verdict')).to be_present
      expect(page_body.at_css('.app-shell')).to be_nil
    end

    it 'queues a manual check on "Check now", the frame then polling until it is stored' do
      expect { post(db_sync_check_path) }.to have_enqueued_job(DriftCheckJob).with(trigger: 'manual')
      expect(response).to redirect_to(db_sync_path)
      get(db_sync_path)
      expect(page_body.at_css('#db-sync-pending')).to be_present
      expect(page_body.at_css('[data-outbox-busy="true"]')).to be_present
    end

    it 'acknowledges the remote writes and queues a check' do
      expect { post(db_sync_acknowledge_path) }.to have_enqueued_job(DriftCheckJob).with(trigger: 'manual')
      expect(Ops::RemoteWrite.acknowledged_at).to be_present
      expect(flash[:notice]).to eq(I18n.t('db_sync.flash.acknowledged'))
    end

    it 'renders a notice with the ops DB missing' do
      allow(Ops::Database).to receive(:state).and_return(:missing)
      get(db_sync_path)
      expect(response).to have_http_status(:success)
      expect(page_body.at_css('#db-sync-ops-missing')).to be_present
      post(db_sync_check_path)
      expect(flash[:alert]).to eq(I18n.t('db_sync.flash.ops_missing'))
    end

    describe 'fetch production dump' do
      let(:dir) { Dir.mktmpdir('db-sync-fetch') }
      let(:dump) { File.join(dir, 'production-0547-backup.sql.bz2').tap { |path| File.write(path, 'x' * 2048) } }

      before(:each) { Ops::Snapshot.where(key: DbRestore::FetchState::KEY).delete_all }
      after(:each) { FileUtils.rm_rf(dir) }

      it 'POST fetch records a running fetch and queues its job' do
        post(db_sync_fetch_path)
        state = DbRestore::FetchState.current
        expect(state).to have_attributes(status: 'running', via: 'page', id: be_present)
        expect(DbRestore::FetchJob).to have_been_enqueued.with(fetch_id: state.id).on_queue('maintenance')
        expect(response).to redirect_to(db_sync_path)
        expect(flash[:notice]).to eq(I18n.t('db_sync.flash.fetch_queued'))
      end

      it 'POST fetch refuses while a fetch runs (page or terminal)' do
        DbRestore::FetchState.start!(via: 'terminal')
        expect { post(db_sync_fetch_path) }.not_to have_enqueued_job(DbRestore::FetchJob)
        expect(flash[:alert]).to eq(I18n.t('db_sync.flash.fetch_running'))
        expect(DbRestore::FetchState.current.via).to eq('terminal')
      end

      it 'shows the fetch button whatever the verdict' do
        FactoryBot.create(:ops_db_fingerprint, api_base_url: api_url)
        get(db_sync_path)
        expect(page_body.at_css('form[action="/db_sync/fetch"] #btn-db-sync-fetch')).to be_present
      end

      it 'shows no fetch card before any fetch' do
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-fetch')).to be_nil
      end

      it 'shows a running fetch and keeps the frame polling' do
        DbRestore::FetchState.start!(via: 'page')
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-fetch')['data-fetch-status']).to eq('running')
        expect(page_body.at_css('[data-outbox-busy="true"]')).to be_present
      end

      it 'says when the running fetch was started from the terminal' do
        DbRestore::FetchState.start!(via: 'terminal')
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-fetch').text).to include('db_restore:rebuild')
      end

      it 'offers to restore the fetched dump through the wizard' do
        state = DbRestore::FetchState.start!(via: 'page')
        DbRestore::FetchState.finish!(dump, id: state.id)
        get(db_sync_path)
        card = page_body.at_css('#db-sync-fetch')
        expect(card['data-fetch-status']).to eq('done')
        expect(card.text).to include(File.basename(dump), '2 KB')
        form = card.at_css('form[action="/db_restore"]')
        expect(form.at_css('input[name="dump"]')['value']).to eq(dump)
        expect(form.at_css('#btn-db-sync-restore-fetched')).to be_present
        expect(page_body.at_css('[data-outbox-busy="true"]')).to be_nil
      end

      it 'says the fetched dump is gone when the file was moved' do
        state = DbRestore::FetchState.start!(via: 'page')
        DbRestore::FetchState.finish!(dump, id: state.id)
        FileUtils.rm(dump)
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-fetch form[action="/db_restore"]')).to be_nil
        expect(page_body.at_css('#db-sync-fetch').text).to include(I18n.t('db_sync.fetch.gone'))
      end

      it 'shows a failed fetch with the command output and the terminal command' do
        state = DbRestore::FetchState.start!(via: 'page')
        DbRestore::FetchState.fail!("'bundle exec cap production db:dump' failed", id: state.id, output: ['Permission denied (publickey)'])
        get(db_sync_path)
        card = page_body.at_css('#db-sync-fetch')
        expect(card['data-fetch-status']).to eq('failed')
        expect(card.text).to include('cap production db:dump', 'Permission denied (publickey)', 'bin/rails db_restore:rebuild')
      end

      it 'says a fetch with no activity for 30 minutes was lost' do
        DbRestore::FetchState.start!(via: 'page')
        travel(31.minutes) { get(db_sync_path) }
        expect(page_body.at_css('#db-sync-fetch')['data-fetch-status']).to eq('lost')
        expect(page_body.at_css('[data-outbox-busy="true"]')).to be_nil
      end
    end

    describe 'remote-writes hint' do
      it 'explains what to do about remote writes on an amber check' do
        FactoryBot.create(:ops_db_fingerprint, :amber, api_base_url: api_url)
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-remote-writes-hint').text.strip).to eq(I18n.t('db_sync.remote_writes_hint'))
      end

      it 'also shows it for remote updates' do
        FactoryBot.create(:ops_db_fingerprint, :amber, api_base_url: api_url,
                                                       reasons: [{ 'code' => 'remote_updated', 'table' => 'meetings', 'local' => nil, 'remote' => nil }])
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-remote-writes-hint')).to be_present
      end

      it 'shows no hint on a red check, even with remote writes among its reasons' do
        FactoryBot.create(:ops_db_fingerprint, :red, api_base_url: api_url,
                                                     reasons: [{ 'code' => 'id_collision', 'table' => 'laps', 'local' => 100, 'remote' => 120 },
                                                               { 'code' => 'remote_writes', 'table' => nil, 'local' => 2, 'remote' => nil }])
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-remote-writes-hint')).to be_nil
      end

      it 'shows no hint on a red check' do
        FactoryBot.create(:ops_db_fingerprint, :red, api_base_url: api_url)
        get(db_sync_path)
        expect(page_body.at_css('#db-sync-remote-writes-hint')).to be_nil
      end
    end
  end

  context 'with an API-offline session' do
    before(:each) do
      sign_in_api_offline(admin_user)
      allow(APIProxy).to receive(:call).with(hash_excluding(url: 'session')).and_raise('no API call expected')
    end

    it 'renders the page from the stored rows (no redirect to Settings)' do
      FactoryBot.create(:ops_db_fingerprint, :amber, api_base_url: api_url)
      get(db_sync_path)
      expect(response).to have_http_status(:success)
      expect(page_body.at_css('#db-sync-verdict')['data-verdict']).to eq('amber')
    end
  end
end
