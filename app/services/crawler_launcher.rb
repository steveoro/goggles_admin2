# frozen_string_literal: true

require 'fileutils'

#
# = CrawlerLauncher
#
# Checks whether the local crawler server (Node, see crawler/) is up and, if not, spawns it
# with `npm start` in the background so that a crawl can be started right away from the UI.
#
# The process is spawned in its own process group, so it survives a restart (or Ctrl-C) of
# the Rails server; its output goes to log/crawler.log and its PID to tmp/pids/crawler.pid.
#
# Such a server lives for days and keeps the code it loaded at its start. On 2026-12-24 one started before a new
# crawler existed answered that crawler's first request with the old one. #ensure_current! (0.20.61) asks the server
# which code it loaded (GET /code_stamp: the server compares it with its files on disk) and renews one left behind:
# it asks the server to stop (POST /quit, refused during a crawl: nothing here ever kills a process) and starts it again.
#
class CrawlerLauncher
  STATUS_URL = "#{CrawlerClient::BASE_URL}status".freeze
  CRAWLER_DIR = Rails.root.join('crawler')
  LOG_PATH = Rails.root.join('log/crawler.log')
  PID_PATH = Rails.root.join('tmp/pids/crawler.pid')

  # Seconds between two checks while waiting for the server to stop or to answer.
  WAIT_STEP = 0.25

  # == Params:
  # - npm_bin: npm executable (default: ENV['CRAWLER_NPM'] or 'npm' from the PATH);
  # - wait_for: max seconds to wait for the server to answer after spawning it (or to go after a stop);
  # - client: the CrawlerClient asking the server for its code and its stop (#ensure_current! only).
  def initialize(npm_bin: ENV.fetch('CRAWLER_NPM', 'npm'), wait_for: 10, client: CrawlerClient.new(timeout: 5, open_timeout: 2))
    @npm_bin = npm_bin
    @wait_for = wait_for
    @client = client
  end

  # Returns true if the crawler server answers to its status endpoint.
  def running?
    RestClient::Request.execute(method: :get, url: STATUS_URL, timeout: 2, open_timeout: 2)
    true
  rescue Errno::ECONNREFUSED, Errno::EHOSTUNREACH, SocketError, RestClient::Exception
    false
  end

  # Starts the crawler server unless it's already running.
  # Returns :already_running, :started or :failed.
  def ensure_running!
    return :already_running if running?

    spawn_server
    wait_until_running ? :started : :failed
  rescue SystemCallError => e
    Rails.logger.error("[CrawlerLauncher] spawn failed: #{e.class}: #{e.message}")
    :failed
  end

  # Makes sure the server runs the crawler code on disk (see the class notes); call it when no crawl is running.
  # Returns:
  # - :current: the server has the code on disk;
  # - :restarted: it had older code (or went down since): a new one answers;
  # - :busy: it has older code but is busy with a crawl: left as it is;
  # - :outdated: it has older code and cannot be renewed from here: it is too old to tell its code or to stop, gave
  #   an answer that cannot be read, or still answers after agreeing to stop;
  # - :failed: the new server does not answer.
  def ensure_current!
    stamp = @client.code_stamp
    return start_missing_server if stamp.unreachable?
    return :outdated unless stamp.ok? && stamp.body.is_a?(Hash)
    return :current unless stamp.body['stale']

    Rails.logger.info("[CrawlerLauncher] crawler server started #{stamp.body['started_at']} with older code " \
                      "(#{stamp.body['loaded']}, on disk #{stamp.body['current']}): renewing it")
    renew_server
  rescue SystemCallError => e
    Rails.logger.error("[CrawlerLauncher] spawn failed: #{e.class}: #{e.message}")
    :failed
  end

  # Returns the [flash_symbol, message] pair describing an #ensure_running! result.
  def self.flash_for(launch_result)
    case launch_result
    when :started
      [:info, I18n.t('federnuoto_watch.crawler.started')]
    when :already_running
      [:notice, I18n.t('federnuoto_watch.crawler.already_running')]
    else
      [:error, I18n.t('federnuoto_watch.crawler.failed', log: LOG_PATH.relative_path_from(Rails.root))]
    end
  end

  private

  def spawn_server
    FileUtils.mkdir_p([LOG_PATH.dirname, PID_PATH.dirname])
    # (The child gets its own copy of the log descriptor, so it's safe to close ours right after spawning)
    pid = File.open(LOG_PATH, 'a') do |log|
      Process.spawn(@npm_bin, 'start', chdir: CRAWLER_DIR.to_s, out: log, err: log, in: File::NULL, pgroup: true)
    end
    Process.detach(pid)
    File.write(PID_PATH, pid.to_s)
    Rails.logger.info("[CrawlerLauncher] spawned '#{@npm_bin} start' (PID #{pid}), logging to #{LOG_PATH}")
  end

  # The server went down between the crawl job's own check and this one: starts it (the new one has the code on disk).
  def start_missing_server
    ensure_running! == :failed ? :failed : :restarted
  end

  # Stops the server (its own exit, on request) and starts a new one. A server that drops the connection while
  # stopping counts as stopping; one that still answers afterwards is left alone (no second server on the same port).
  def renew_server
    quit = @client.quit
    return :busy if quit.code == 409
    return :outdated unless (quit.ok? || quit.unreachable?) && wait_until { !running? }

    spawn_server
    wait_until_running ? :restarted : :failed
  end

  def wait_until_running = wait_until { running? }

  # True as soon as the block is, false after @wait_for seconds.
  def wait_until
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait_for
    loop do
      return true if yield
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep(WAIT_STEP)
    end
  end
end
