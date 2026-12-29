# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Crawler::RunWatcher do
  subject(:watcher) { described_class.new(client: instance_double(CrawlerClient), launcher_factory: -> { launcher }) }

  let(:launcher) { instance_double(CrawlerLauncher, ensure_current!: result) }

  # (0.20.61) The check of the server's code before a crawl (CrawlerLauncher#ensure_current!).
  describe '#ensure_current!' do
    %i[current restarted].each do |outcome|
      context "when the launcher answers :#{outcome}" do
        let(:result) { outcome }

        it 'lets the crawl go on' do
          expect { watcher.ensure_current! }.not_to raise_error
          expect(launcher).to have_received(:ensure_current!).once
        end
      end
    end

    context 'when the server runs older code and cannot be stopped from here' do
      let(:result) { :outdated }

      it 'fails, telling how to stop it' do
        expect { watcher.ensure_current! }
          .to raise_error(described_class::Failure, %r{older code.*pkill -f "node server/index\.js"})
      end
    end

    context 'when the server runs older code and is busy with a crawl' do
      let(:result) { :busy }

      it 'fails, telling to crawl again later' do
        expect { watcher.ensure_current! }.to raise_error(described_class::Failure, /older code.*busy/)
      end
    end

    context 'when the new server does not start' do
      let(:result) { :failed }

      it 'fails, naming the crawler log' do
        expect { watcher.ensure_current! }.to raise_error(described_class::Failure, %r{cannot be started \(see log/crawler\.log\)})
      end
    end
  end
end
