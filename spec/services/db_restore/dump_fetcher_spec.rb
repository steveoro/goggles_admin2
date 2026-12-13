# frozen_string_literal: true

require 'rails_helper'

# Fetching a production dump for db_restore:rebuild, with a fake command runner (never cap, SSH nor a real
# goggles_main folder).
RSpec.describe DbRestore::DumpFetcher do
  # Records [argv, chdir]; on CAP_GET writes the "downloaded" file unless told otherwise; fails on +fail_on+.
  let(:fake_runner_class) do
    Class.new do
      attr_reader :calls
      attr_accessor :fail_on, :write_download

      def initialize(dump_dir)
        @dump_dir = dump_dir
        @calls = []
        @write_download = true
      end

      def call(argv, chdir:)
        @calls << [argv, chdir]
        return false if argv == fail_on

        File.write(File.join(@dump_dir, DbRestore::DumpFetcher::DOWNLOADED), 'fresh') if argv == DbRestore::DumpFetcher::CAP_GET && write_download
        true
      end
    end
  end
  let(:main_root) { Dir.mktmpdir('goggles_main') }
  let(:dump_dir) { File.join(main_root, 'db/dump').tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:runner) { fake_runner_class.new(dump_dir) }
  let(:out) { StringIO.new }

  after(:each) do
    FileUtils.rm_rf(main_root)
    Ops::Database.reset_state!
  end

  def fetcher(index:)
    described_class.new(main_root:, runner:, out:, index_source: -> { index })
  end

  it 'runs the two cap commands in goggles_main, then names the download after the last applied script' do
    path = fetcher(index: 545).call
    expect(runner.calls).to eq([[described_class::CAP_DUMP, main_root], [described_class::CAP_GET, main_root]])
    expect(path).to eq(File.join(main_root, 'db/dump/production-0545-backup.sql.bz2'))
    expect(File.read(path)).to eq('fresh')
    expect(File).not_to exist(File.join(main_root, 'db/dump/production.sql.bz2'))
    expect(File.read(File.join(main_root, 'db/dump/development.sql.bz2'))).to eq('fresh')
    expect(out.string).to include('production-0545-backup.sql.bz2', 'development.sql.bz2')
  end

  it 'never overwrites a numbered dump: adds -2, then -3' do
    File.write(File.join(dump_dir, 'production-0545-backup.sql.bz2'), 'old')
    File.write(File.join(dump_dir, 'production-0545-backup-2.sql.bz2'), 'older')
    expect(File.basename(fetcher(index: 545).call)).to eq('production-0545-backup-3.sql.bz2')
    expect(File.read(File.join(dump_dir, 'production-0545-backup.sql.bz2'))).to eq('old')
    expect(File.read(File.join(dump_dir, 'production-0545-backup-2.sql.bz2'))).to eq('older')
  end

  it 'stops before renaming when a cap command fails, leaving a stale download alone' do
    File.write(File.join(dump_dir, 'production.sql.bz2'), 'stale')
    runner.fail_on = described_class::CAP_GET
    expect { fetcher(index: 545).call }.to raise_error(DbRestore::CommandFailed, /db:dump\[get\]/)
    expect(File.read(File.join(dump_dir, 'production.sql.bz2'))).to eq('stale')
    expect(Dir.children(dump_dir)).to contain_exactly('production.sql.bz2')
  end

  it 'does not download when the remote dump fails' do
    runner.fail_on = described_class::CAP_DUMP
    expect { fetcher(index: 545).call }.to raise_error(DbRestore::CommandFailed, /db:dump/)
    expect(runner.calls.size).to eq(1)
    expect(Dir.children(dump_dir)).to be_empty
  end

  it 'refuses when the download is missing after the cap commands' do
    runner.write_download = false
    expect { fetcher(index: 545).call }.to raise_error(DbRestore::Refused)
    expect(Dir.children(dump_dir)).to be_empty
  end

  it 'refuses when goggles_main has no dump folder, running nothing' do
    runner # (built first: its folder must not come back)
    FileUtils.rm_rf(File.join(main_root, 'db'))
    expect { described_class.new(main_root:, runner:, out:, index_source: -> { 1 }).call }.to raise_error(DbRestore::Refused)
    expect(runner.calls).to be_empty
  end

  it '.last_applied_seq is the highest applied or executed_unreported script' do
    data_root = Dir.mktmpdir('outbox')
    %w[0007-a-lt4.sql:applied 0008-b-lt4.sql:executed_unreported 0009-c-lt4.sql:pending].each do |item|
      name, state = item.split(':')
      create_sql_script(data_root, "results.new/262/#{name}", state:)
    end
    expect(described_class.last_applied_seq).to eq(8)
  ensure
    FileUtils.rm_rf(data_root)
  end

  it '.default_main_root is the goggles_main folder next to this app' do
    expect(described_class.default_main_root).to eq(File.expand_path('../goggles_main', Rails.root))
  end
end
