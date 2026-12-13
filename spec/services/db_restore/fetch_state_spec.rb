# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DbRestore::FetchState do
  include ActiveSupport::Testing::TimeHelpers

  let(:dir) { Dir.mktmpdir('fetch-state') }
  let(:dump) { File.join(dir, 'production-0547-backup.sql.bz2').tap { |path| File.write(path, '12345') } }

  before(:each) { Ops::Snapshot.where(key: described_class::KEY).delete_all }
  after(:each) { FileUtils.rm_rf(dir) }

  it 'is nil before any fetch' do
    expect(described_class.current).to be_nil
    expect(described_class.running?).to be(false)
  end

  it 'starts, then finishes with the dump size' do
    state = described_class.start!(via: 'page')
    expect(described_class.current).to have_attributes(status: 'running', via: 'page', running?: true, started_at: be_within(2.seconds).of(Time.current))
    expect(described_class.running?).to be(true)
    described_class.finish!(dump, id: state.id)
    expect(described_class.current).to have_attributes(status: 'done', done?: true, dump_path: dump, dump_basename: File.basename(dump),
                                                       bytes: 5, dump_present?: true, finished_at: be_present)
    expect(described_class.running?).to be(false)
  end

  it 'refuses a second start while one runs' do
    described_class.start!(via: 'terminal')
    expect { described_class.start!(via: 'page') }.to raise_error(DbRestore::Refused)
    expect(described_class.current.via).to eq('terminal')
  end

  it 'counts a fetch with no activity for 30 minutes as lost, and lets a new one start' do
    expect(described_class::LOST_AFTER).to eq(30.minutes)
    described_class.start!(via: 'page')
    travel(31.minutes) do
      expect(described_class.current).to have_attributes(lost?: true, running?: false)
      expect(described_class.running?).to be(false)
      expect(described_class.start!(via: 'page')).to be_running
    end
  end

  it 'keeps a fetch with recent activity running past 30 minutes from its start' do
    state = described_class.start!(via: 'page')
    travel(25.minutes) { described_class.touch!(id: state.id) }
    travel(40.minutes) { expect(described_class.current).to have_attributes(running?: true, active_at: be_present) }
    travel(56.minutes) { expect(described_class.current.lost?).to be(true) }
  end

  it 'leaves a finished fetch alone on touch!' do
    state = described_class.start!(via: 'page')
    described_class.fail!('boom', id: state.id)
    described_class.touch!(id: state.id)
    expect(described_class.current).to have_attributes(failed?: true, active_at: nil)
  end

  it 'records a failure with the output tail' do
    state = described_class.start!(via: 'page')
    described_class.fail!("'cap production db:dump' failed", id: state.id, output: ['Permission denied (publickey)'])
    expect(described_class.current).to have_attributes(failed?: true, error: "'cap production db:dump' failed",
                                                       output: ['Permission denied (publickey)'], finished_at: be_present)
  end

  it 'says the dump is gone when the file was moved' do
    state = described_class.start!(via: 'page')
    described_class.finish!(dump, id: state.id)
    FileUtils.rm(dump)
    expect(described_class.current.dump_present?).to be(false)
  end

  it 'gives the fetcher an output that also reports activity' do
    io = StringIO.new
    state = described_class.start!(via: 'terminal')
    described_class.activity_out(io, id: state.id).puts('- Running cap')
    expect(io.string).to eq("- Running cap\n")
    expect(described_class.current.active_at).to be_present
  end

  it 'gives each fetch its own id' do
    first = described_class.start!(via: 'page')
    described_class.fail!('boom', id: first.id)
    second = described_class.start!(via: 'page')
    expect([first.id, second.id]).to all(be_present)
    expect(second.id).not_to eq(first.id)
  end

  it 'writes nothing for another fetch' do
    state = described_class.start!(via: 'page')
    described_class.finish!(dump, id: 'another')
    described_class.fail!('boom', id: 'another')
    described_class.touch!(id: 'another')
    described_class.mark_job_started!(id: 'another')
    expect(described_class.current).to have_attributes(status: 'running', id: state.id, active_at: nil, job_started_at: nil)
  end

  it 'marks the start of the job of a fetch' do
    state = described_class.start!(via: 'page')
    described_class.mark_job_started!(id: state.id)
    expect(described_class.current.job_started_at).to be_present
  end

  it 'stores a failure whose output is not valid UTF-8' do
    state = described_class.start!(via: 'page')
    described_class.fail!("caf\xE9 failed".b, id: state.id, output: ["caf\xE9 ".b + "\u2714".b])
    expect(described_class.current).to have_attributes(failed?: true, error: 'caf? failed', output: ["caf? \u2714"])
  end

  it 'is nil without the ops DB' do
    allow(Ops).to receive(:available?).and_return(false)
    expect(described_class.current).to be_nil
  end
end
