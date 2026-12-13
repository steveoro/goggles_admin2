# frozen_string_literal: true

module DbRestore
  #
  # = DbRestore::CommandCapture
  #
  # Runner of DbRestore::DumpFetcher for DbRestore::FetchJob, where no terminal is attached: each command runs outside
  # this app's bundle, in its own process group, with no input (an SSH passphrase prompt fails instead of waiting),
  # and its output (stdout + stderr) is kept as the last lines, shown by the DB sync page; a command still running
  # after the timeout is killed (TERM, then KILL). It is also the fetcher's +out+ (#puts): the progress lines are kept
  # with the output. Every line is scrubbed (DbRestore.scrub, '--password=' values, terminal colours).
  # +on_activity+ is called on the first line and then at most once every +activity_every+ seconds while lines come
  # (DbRestore::FetchJob: DbRestore::FetchState.touch!, so that a long but healthy fetch is never taken as lost).
  #
  # == Usage
  #   capture = DbRestore::CommandCapture.new
  #   DbRestore::DumpFetcher.new(runner: capture, out: capture).call
  #   capture.tail   # => ["- Running 'bundle exec cap production db:dump' in ...", "00:01 db:dump", ...]
  #
  class CommandCapture
    TIMEOUT = 20.minutes
    ACTIVITY_EVERY = 60 # seconds
    TAIL_LINES = 40
    KILL_GRACE = 5 # seconds between TERM and KILL
    PASSWORD_OPTION = /(--password=)("[^"]*"|'[^']*'|\S+)/
    ANSI_CODES = /\e\[[\d;]*[A-Za-z]/

    # == Params
    # - timeout: seconds (or a Duration) a command may run; tail_lines: how many output lines are kept;
    # - on_activity: callable run when lines come (throttled to one call every +activity_every+ seconds).
    def initialize(timeout: TIMEOUT, tail_lines: TAIL_LINES, on_activity: nil, activity_every: ACTIVITY_EVERY)
      @timeout = timeout.to_f
      @tail_lines = tail_lines
      @on_activity = on_activity
      @activity_every = activity_every.to_f
      @last_activity = nil
      @lines = []
    end

    # The last lines printed (#puts) or output by the commands, oldest first.
    def tail
      @lines.dup
    end

    # Keeps a progress line (DbRestore::DumpFetcher's +out+).
    def puts(line = '')
      line.to_s.each_line { |part| keep(part) }
      nil
    end

    # Runs +argv+ in +chdir+. Returns true when it exited with 0.
    def call(argv, chdir:)
      reader, writer = IO.pipe
      pid = Bundler.with_unbundled_env do
        Process.spawn(*argv, chdir: chdir.to_s, in: File::NULL, out: writer, err: writer, pgroup: true)
      end
      writer.close
      read_until_exit(pid, reader)&.success? == true
    rescue SystemCallError => e
      keep("#{argv.first}: #{e.message}")
      false
    ensure
      [writer, reader].each { |io| io.close if io && !io.closed? }
    end

    private

    # Keeps the output until the command exits; returns its Process::Status, or nil when it was killed.
    def read_until_exit(pid, reader)
      deadline = monotonic + @timeout
      pending = read_output(reader, deadline)
      keep(pending) unless pending.empty?
      status = wait_for(pid, deadline)
      status || kill!(pid)
    end

    # Reads +reader+ until EOF or +deadline+, keeping each complete line; returns the incomplete last one.
    def read_output(reader, deadline)
      buffer = +''
      loop do
        remaining = deadline - monotonic
        break if remaining <= 0
        next unless reader.wait_readable(remaining)

        chunk = reader.read_nonblock(4096, exception: false)
        break if chunk.nil?
        next if chunk == :wait_readable

        buffer << chunk
        *complete, buffer = buffer.split("\n", -1)
        complete.each { |line| keep(line) }
      end
      buffer
    end

    # The exit status of +pid+, or nil when it is still running at +deadline+.
    def wait_for(pid, deadline)
      loop do
        _, status = Process.wait2(pid, Process::WNOHANG)
        return status if status
        return nil if monotonic >= deadline

        sleep(0.05)
      end
    end

    # Kills the process group of +pid+ (TERM, then KILL after KILL_GRACE seconds). Returns nil.
    def kill!(pid)
      signal_group('TERM', pid)
      signal_group('KILL', pid) unless wait_for(pid, monotonic + KILL_GRACE)
      reap(pid)
      keep("(killed after #{@timeout >= 1 ? @timeout.round : @timeout} s)")
      nil
    end

    def signal_group(signal, pid)
      Process.kill(signal, -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def reap(pid)
      Process.wait(pid)
    rescue Errno::ECHILD
      nil
    end

    def keep(line)
      text = line.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')
      text = DbRestore.scrub(text.delete("\r").chomp.gsub(ANSI_CODES, ''))
      @lines << text.gsub(PASSWORD_OPTION, "\\1#{DbRestore::FILTERED}")
      @lines.shift while @lines.size > @tail_lines
      report_activity
    end

    def report_activity
      return unless @on_activity
      return if @last_activity && monotonic - @last_activity < @activity_every

      @last_activity = monotonic
      @on_activity.call
    end

    def monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
