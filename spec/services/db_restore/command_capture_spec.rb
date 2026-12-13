# frozen_string_literal: true

require 'rails_helper'

# Plain 'sh -c' commands in a temporary folder: never cap, never SSH.
RSpec.describe DbRestore::CommandCapture do
  subject(:capture) { described_class.new }

  let(:dir) { Dir.mktmpdir('command-capture') }

  after(:each) { FileUtils.rm_rf(dir) }

  it 'returns true and keeps the output of a successful command' do
    expect(capture.call(['sh', '-c', 'echo hello; echo oops >&2'], chdir: dir)).to be(true)
    expect(capture.tail).to include('hello', 'oops')
  end

  it 'returns false on a non-zero exit' do
    expect(capture.call(['sh', '-c', 'exit 3'], chdir: dir)).to be(false)
  end

  it 'runs the command in the given folder' do
    capture.call(%w[pwd], chdir: dir)
    expect(capture.tail).to include(File.realpath(dir))
  end

  it 'gives the command no input, so a prompt fails instead of waiting' do
    expect(capture.call(['sh', '-c', 'read answer || echo no-input; exit 1'], chdir: dir)).to be(false)
    expect(capture.tail).to include('no-input')
  end

  it 'kills a command running past the timeout' do
    quick = described_class.new(timeout: 0.5)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    expect(quick.call(['sh', '-c', 'sleep 10'], chdir: dir)).to be(false)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 5
    expect(quick.tail.last).to match(/killed after/i)
  end

  it 'runs outside this app bundle' do
    capture.call(['sh', '-c', 'echo "gemfile=${BUNDLE_GEMFILE:-none}"'], chdir: dir)
    expect(capture.tail).to include('gemfile=none')
  end

  it 'keeps only the last lines, the progress lines included' do
    small = described_class.new(tail_lines: 2)
    small.puts('- Running cap')
    small.call(['sh', '-c', 'echo a; echo b; echo c'], chdir: dir)
    expect(small.tail).to eq(%w[b c])
  end

  it 'kills a command after 20 minutes by default' do
    expect(described_class::TIMEOUT).to eq(20.minutes)
  end

  it 'reports activity on the first line, then at most once per interval' do
    calls = 0
    throttled = described_class.new(on_activity: -> { calls += 1 })
    throttled.puts('- Running cap')
    throttled.call(['sh', '-c', 'echo a; echo b'], chdir: dir)
    expect(calls).to eq(1)
  end

  it 'reports every line as activity with no interval' do
    calls = 0
    eager = described_class.new(on_activity: -> { calls += 1 }, activity_every: 0)
    eager.puts('- Running cap')
    eager.call(['sh', '-c', 'echo a; echo b'], chdir: dir)
    expect(calls).to eq(3)
  end

  it 'keeps the output as valid UTF-8 text, invalid bytes replaced' do
    capture.call(['sh', '-c', "printf 'caf\\351 \\342\\234\\224 ok\\n'"], chdir: dir)
    line = capture.tail.last
    expect(line.encoding).to eq(Encoding::UTF_8)
    expect(line).to be_valid_encoding
    expect(line).to eq("caf? \u2714 ok")
  end

  it 'records a command that cannot start as a failure' do
    expect(capture.call(%w[no-such-command-here], chdir: dir)).to be(false)
    expect(capture.tail.last).to include('no-such-command-here')
  end

  it 'scrubs API tokens and passwords from the output' do
    capture.call(['sh', '-c', 'echo "token eyJhbGciOi.eyJzdWIiOjF9.c2lnbmF0dXJl"; echo \'mysqldump --password="s3 cret" goggles\''], chdir: dir)
    expect(capture.tail.join).not_to include('eyJzdWIiOjF9', 's3 cret')
    expect(capture.tail.join).to include('[FILTERED]', 'goggles')
  end
end
