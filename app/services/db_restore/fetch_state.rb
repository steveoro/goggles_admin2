# frozen_string_literal: true

module DbRestore
  #
  # = DbRestore::FetchState
  #
  # The last fetch of a production dump (DbRestore::DumpFetcher), from the DB sync page (DbRestore::FetchJob) or from
  # bin/rails db_restore:rebuild: one ops snapshot ('db_restore.fetch') read by the DB sync page and written by the
  # controller, the job and the terminal command. One fetch at a time: #start! refuses while another one runs.
  # A running fetch reports its activity (#touch!: a cap output line, the next command); one with no activity for
  # LOST_AFTER (server restarted, job lost) counts as lost: a new one may start.
  # Each fetch has its own id (#start!): every later write names it and is dropped when another fetch took the record
  # meanwhile (a stale job, a fetch taken as lost), so no fetch ever writes over another one's state.
  #
  # Payload: id, status ('running' | 'done' | 'failed'), via ('page' | 'terminal'), started_at, job_started_at
  # (DbRestore::FetchJob: a job finding it set is a re-run after a restart), active_at, finished_at (ISO 8601),
  # dump_path, bytes, error, output (the last lines of cap's output, scrubbed, UTF-8).
  #
  # == Usage
  #   state = DbRestore::FetchState.start!(via: 'page')   # raises DbRestore::Refused while a fetch runs
  #   DbRestore::FetchState.finish!(path, id: state.id)    # or .fail!(message, id: state.id, output: capture.tail)
  #   DbRestore::FetchState.current                # => FetchState or nil
  #
  class FetchState
    KEY = 'db_restore.fetch'
    LOST_AFTER = 30.minutes

    # An +out+ for DbRestore::DumpFetcher that also reports activity: each progress line starts the next command
    # (bin/rails db_restore:rebuild, whose cap output goes straight to the terminal).
    ActivityOut = Struct.new(:io, :id) do
      def puts(*lines)
        io.puts(*lines)
        FetchState.touch!(id:)
        nil
      end
    end

    attr_reader :id, :status, :via, :started_at, :job_started_at, :active_at, :finished_at, :dump_path, :bytes, :error, :output

    # The last fetch, or nil (none yet, or no ops DB). Never raises.
    def self.current
      Ops.safely do
        next unless Ops.available?

        payload = Ops::Snapshot.read(KEY)&.payload
        new(payload) if payload.is_a?(Hash)
      end
    end

    # True while a fetch runs (and is not lost).
    def self.running?
      current&.running? == true
    end

    # Records a new running fetch. Raises DbRestore::Refused while another one runs.
    def self.start!(via:)
      Ops::Snapshot.transaction do
        raise Refused, 'a production dump is already being fetched' if running?

        write!('id' => SecureRandom.hex(8), 'status' => 'running', 'via' => via.to_s, 'started_at' => Time.current.iso8601)
      end
    end

    # +io+ wrapped in an ActivityOut reporting the activity of fetch +id+.
    def self.activity_out(io, id:)
      ActivityOut.new(io, id)
    end

    # Records some activity of the running fetch +id+ (no-op otherwise). Never raises.
    def self.touch!(id:)
      Ops.safely { update_if!(id, { 'active_at' => Time.current.iso8601 }, running_only: true) }
    end

    # Records that the job of fetch +id+ started (a job finding it set is a re-run after a restart).
    def self.mark_job_started!(id:)
      update_if!(id, { 'job_started_at' => Time.current.iso8601 })
    end

    # Records the dump of fetch +id+ at +path+.
    def self.finish!(path, id:)
      update_if!(id, { 'status' => 'done', 'finished_at' => Time.current.iso8601, 'dump_path' => path.to_s,
                       'bytes' => File.size?(path.to_s).to_i, 'error' => nil, 'output' => [] })
    end

    # Records the failure of fetch +id+: +error+ and the last lines of the output.
    def self.fail!(error, id:, output: [])
      update_if!(id, { 'status' => 'failed', 'finished_at' => Time.current.iso8601, 'error' => utf8(error),
                       'output' => Array(output).map { |line| utf8(line) } })
    end

    # Merges +attributes+ into the record when it is the one of fetch +id+ (and still running, with +running_only+).
    # Returns the new FetchState, or nil when nothing was written.
    def self.update_if!(id, attributes, running_only: false)
      Ops::Snapshot.transaction do
        payload = Ops::Snapshot.read(KEY)&.payload
        next unless payload.is_a?(Hash) && id.present? && payload['id'] == id.to_s
        next if running_only && !new(payload).running?

        write!(payload.merge(attributes))
      end
    end
    private_class_method :update_if!

    # +text+ as valid UTF-8 (invalid bytes replaced by '?'): the snapshot payload is JSON.
    def self.utf8(text)
      text.to_s.dup.force_encoding(Encoding::UTF_8).scrub('?')
    end
    private_class_method :utf8

    def self.write!(payload)
      Ops::Snapshot.write!(KEY, payload, source: "db_restore.fetch:#{payload['via']}")
      new(payload)
    end
    private_class_method :write!

    def initialize(payload)
      @id = payload['id'].presence
      @status = payload['status'].to_s
      @via = payload['via'].to_s
      @started_at = parse_time(payload['started_at'])
      @job_started_at = parse_time(payload['job_started_at'])
      @active_at = parse_time(payload['active_at'])
      @finished_at = parse_time(payload['finished_at'])
      @dump_path = payload['dump_path'].presence
      @bytes = payload['bytes'].to_i
      @error = payload['error'].presence
      @output = Array(payload['output'])
    end

    # Running and not lost.
    def running?(now: Time.current)
      status == 'running' && !lost?(now:)
    end

    # Still 'running' with no activity (nor start) for LOST_AFTER, or without a start time.
    def lost?(now: Time.current)
      last_sign = [started_at, active_at].compact.max
      status == 'running' && (last_sign.nil? || last_sign < now - LOST_AFTER)
    end

    def done?
      status == 'done'
    end

    def failed?
      status == 'failed'
    end

    def dump_basename
      dump_path && File.basename(dump_path)
    end

    # True while the fetched dump is still where it was saved.
    def dump_present?
      dump_path.present? && File.file?(dump_path)
    end

    private

    def parse_time(value)
      value.present? ? Time.zone.parse(value.to_s) : nil
    rescue ArgumentError
      nil
    end
  end
end
