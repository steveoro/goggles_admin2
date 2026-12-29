# frozen_string_literal: true

require 'rails_helper'

RSpec.describe CrawlerLauncher do
  subject(:launcher) { described_class.new(npm_bin: 'fake-npm', wait_for: 1) }

  let(:status_url) { described_class::STATUS_URL }

  describe '#running?' do
    it 'is true when the crawler status endpoint answers' do
      stub_request(:get, status_url).to_return(status: 200, body: '{}')
      expect(launcher.running?).to be true
    end

    it 'is false when the connection is refused' do
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED)
      expect(launcher.running?).to be false
    end

    it 'is false on HTTP errors' do
      stub_request(:get, status_url).to_return(status: 500)
      expect(launcher.running?).to be false
    end
  end

  describe '#ensure_running!' do
    before(:each) do
      allow(Process).to receive(:spawn).and_return(4242)
      allow(Process).to receive(:detach)
      allow(File).to receive(:write).and_call_original
      allow(File).to receive(:write).with(described_class::PID_PATH, '4242')
    end

    it 'returns :already_running without spawning anything when the server is up' do
      stub_request(:get, status_url).to_return(status: 200, body: '{}')
      expect(launcher.ensure_running!).to eq(:already_running)
      expect(Process).not_to have_received(:spawn)
    end

    it 'spawns `npm start` in the crawler folder (own process group) and returns :started once it answers' do
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED).then.to_return(status: 200, body: '{}')
      expect(launcher.ensure_running!).to eq(:started)
      expect(Process).to have_received(:spawn).with(
        'fake-npm', 'start', hash_including(chdir: Rails.root.join('crawler').to_s, pgroup: true)
      )
      expect(Process).to have_received(:detach).with(4242)
      expect(File).to have_received(:write).with(described_class::PID_PATH, '4242')
    end

    it 'returns :failed when the server never answers' do
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED)
      expect(launcher.ensure_running!).to eq(:failed)
    end

    it 'returns :failed when npm cannot be spawned' do
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED)
      allow(Process).to receive(:spawn).and_raise(Errno::ENOENT)
      expect(launcher.ensure_running!).to eq(:failed)
    end
  end

  # (0.20.61) A running server keeps the code it loaded at its start: on 2026-12-24 a server started before a new
  # crawler existed answered that crawler's first request with the old one.
  describe '#ensure_current!' do
    subject(:launcher) { described_class.new(npm_bin: 'fake-npm', wait_for: 0.3) }

    let(:stamp_url) { "#{CrawlerClient::BASE_URL}code_stamp" }
    let(:quit_url) { "#{CrawlerClient::BASE_URL}quit" }
    let(:up) { { status: 200, body: '{}' } }

    def stamp(stale) = { status: 200, body: { loaded: 'aaa', current: stale ? 'bbb' : 'aaa', stale:, started_at: '2026-12-24T14:40:52Z' }.to_json }

    before(:each) do
      allow(Process).to receive(:spawn).and_return(4242)
      allow(Process).to receive(:detach)
      allow(File).to receive(:write).and_call_original
      allow(File).to receive(:write).with(described_class::PID_PATH, '4242')
    end

    it 'leaves a server with the code on disk alone' do
      stub_request(:get, stamp_url).to_return(stamp(false))
      quit = stub_request(:post, quit_url)
      expect(launcher.ensure_current!).to eq(:current)
      expect(quit).not_to have_been_requested
      expect(Process).not_to have_received(:spawn)
    end

    it 'stops a server with older code, waits for it to go and starts a new one' do
      stub_request(:get, stamp_url).to_return(stamp(true))
      quit = stub_request(:post, quit_url).to_return(status: 200, body: { quitting: true }.to_json)
      stub_request(:get, status_url).to_return(up).then.to_raise(Errno::ECONNREFUSED).then.to_return(up)
      expect(launcher.ensure_current!).to eq(:restarted)
      expect(quit).to have_been_requested.once
      expect(Process).to have_received(:spawn).once.with('fake-npm', 'start', hash_including(chdir: Rails.root.join('crawler').to_s))
    end

    it 'never stops a server busy with a crawl' do
      stub_request(:get, stamp_url).to_return(stamp(true))
      stub_request(:post, quit_url).to_return(status: 409, body: { error: 'A crawl is running' }.to_json)
      expect(launcher.ensure_current!).to eq(:busy)
      expect(Process).not_to have_received(:spawn)
    end

    it 'cannot renew a server too old to tell its code (no /code_stamp)' do
      stub_request(:get, stamp_url).to_return(status: 404, body: 'Cannot GET /code_stamp')
      quit = stub_request(:post, quit_url)
      expect(launcher.ensure_current!).to eq(:outdated)
      expect(quit).not_to have_been_requested
      expect(Process).not_to have_received(:spawn)
    end

    it 'takes an answer it cannot read for a server it cannot renew' do
      stub_request(:get, stamp_url).to_return(status: 200, body: 'garbage')
      expect(launcher.ensure_current!).to eq(:outdated)
      stub_request(:get, stamp_url).to_return(status: 500)
      expect(launcher.ensure_current!).to eq(:outdated)
      expect(Process).not_to have_received(:spawn)
    end

    it 'starts no second server while the old one still answers' do
      stub_request(:get, stamp_url).to_return(stamp(true))
      stub_request(:post, quit_url).to_return(status: 200, body: { quitting: true }.to_json)
      stub_request(:get, status_url).to_return(up)
      expect(launcher.ensure_current!).to eq(:outdated)
      expect(Process).not_to have_received(:spawn)
    end

    it 'returns :failed when the new server never answers' do
      stub_request(:get, stamp_url).to_return(stamp(true))
      stub_request(:post, quit_url).to_return(status: 200, body: { quitting: true }.to_json)
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED)
      expect(launcher.ensure_current!).to eq(:failed)
      expect(Process).to have_received(:spawn).once
    end

    it 'starts a server that went down since (nothing answers the question)' do
      stub_request(:get, stamp_url).to_raise(Errno::ECONNREFUSED)
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED).then.to_return(up)
      expect(launcher.ensure_current!).to eq(:restarted)
      expect(Process).to have_received(:spawn).once
    end

    it 'goes on when the server drops the connection while stopping' do
      stub_request(:get, stamp_url).to_return(stamp(true))
      stub_request(:post, quit_url).to_raise(Errno::ECONNRESET)
      stub_request(:get, status_url).to_raise(Errno::ECONNREFUSED).then.to_return(up)
      expect(launcher.ensure_current!).to eq(:restarted)
    end
  end

  describe '.flash_for' do
    it 'maps each result to a flash symbol & message' do
      expect(described_class.flash_for(:started).first).to eq(:info)
      expect(described_class.flash_for(:already_running).first).to eq(:notice)
      expect(described_class.flash_for(:failed)).to match([:error, a_string_including('log/crawler.log')])
    end
  end
end
