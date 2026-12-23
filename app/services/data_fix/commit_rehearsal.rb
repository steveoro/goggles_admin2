# frozen_string_literal: true

require 'digest'
require 'zlib'

module DataFix
  #
  # = DataFix::CommitRehearsal
  #
  # The last commit rehearsal of one source (plan phase E), kept in two ops snapshots: 'data_fix.rehearsal:<sha1 of
  # the source path>' (state, request, progress, stats, SQL statement counts, error, in-transaction checks) and
  # 'data_fix.rehearsal_sql:<sha1>' (the SQL text, deflated: for reading and download only, never registered in the
  # Outbox).
  #
  # The rehearsal itself is the commit path rolled back (DataFix::CommitRunner, see its 'Rehearsal' section), run by
  # DataFixCommitJob on an operator click (DataFix::CommitsController#rehearse_commit): .request! stores the queued
  # request, #perform (inside the job) claims it, re-runs the guards and the preflight of a commit, yields to the job
  # for the run itself and stores the outcome (#finish!), with the ops event 'datafix.rehearsed' /
  # 'datafix.rehearsal_failed'. This class never runs, enqueues or commits anything itself.
  #
  # Statuses: queued, running (pending); rehearsed, failed, refused (finished). #outdated? tells a finished rehearsal
  # whose inputs (phase files, staging rows, DB generation) changed since its request.
  #
  # == Usage
  #   rehearsal = DataFix::CommitRehearsal.request!(source_path:, file_path:, user_id:, drift_ack:, create_anyway:, relays_ack:)
  #   DataFix::CommitRehearsal.for(source_path).perform(job_id:) { |rehearsal, progress| ... } # (DataFixCommitJob)
  #
  class CommitRehearsal
    PENDING = %w[queued running].freeze
    STATUSES = (PENDING + %w[rehearsed failed refused]).freeze
    # Leading statement verbs counted in the SQL (by table).
    VERBS = { 'INSERT INTO' => 'insert', 'UPDATE' => 'update', 'DELETE FROM' => 'delete' }.freeze
    STATEMENT_REGEXP = /^(INSERT INTO|UPDATE|DELETE FROM)\s+`?(\w+)`?/

    attr_reader :source_path, :payload

    def self.key(source_path) = "data_fix.rehearsal:#{Digest::SHA1.hexdigest(source_path.to_s)}"
    def self.sql_key(source_path) = "data_fix.rehearsal_sql:#{Digest::SHA1.hexdigest(source_path.to_s)}"

    # The stored rehearsal of +source_path+ (an empty one when none: #status nil).
    def self.for(source_path)
      new(source_path, Ops.safely({}) { Ops.available? ? Ops::Snapshot.read(key(source_path))&.payload.to_h : {} } || {})
    end

    # Stores a queued request (replacing the last rehearsal and its SQL). Returns the CommitRehearsal, or nil without
    # the ops DB or while another rehearsal of the source is pending.
    def self.request!(source_path:, file_path:, user_id:, drift_ack: false, create_anyway: false, relays_ack: false)
      current = self.for(source_path)
      return nil if current.pending? || !Ops.available?

      payload = { 'status' => 'queued', 'source_path' => source_path.to_s, 'file_path' => file_path.to_s, 'requested_by_user_id' => user_id,
                  'requested_at' => Time.current.utc.iso8601, 'drift_ack' => drift_ack == true, 'create_anyway' => create_anyway == true,
                  'relays_ack' => relays_ack == true, 'inputs_digest' => inputs_digest(source_path) }
      Ops.safely do
        Ops::Snapshot.where(key: sql_key(source_path)).delete_all
        new(source_path, payload).tap(&:save!)
      end
    end

    # Digest of what a rehearsal reads: the source and phase files (mtime, size), the staging rows (count, last
    # update per table) and the DB generation of the local commits.
    def self.inputs_digest(source_path)
      resolver = DataFix::SourceResolver.new
      files = [source_path, *(1..5).map { |phase| resolver.default_phase_path_for(source_path.to_s, phase) }]
      parts = files.map { |path| File.exist?(path) ? [File.mtime(path).to_r.to_s, File.size(path)] : nil }
      parts << DataFix::StagingPurger::TABLES.values.map do |table|
        table.where(phase_file_path: source_path.to_s).pick(Arel.sql('COUNT(*)'), Arel.sql('MAX(updated_at)'))
      end
      Digest::SHA256.hexdigest([parts, DataFix::Pipeline.db_generation].inspect)
    end

    def initialize(source_path, payload)
      @source_path = source_path.to_s
      @payload = payload.to_h.stringify_keys
    end

    def status = payload['status']
    def present? = STATUSES.include?(status)
    def pending? = PENDING.include?(status)
    def finished? = present? && !pending?
    def rehearsed? = status == 'rehearsed'
    def file_path = payload['file_path'].presence || source_path
    def requested_by_user_id = payload['requested_by_user_id']
    def drift_ack? = payload['drift_ack'] == true
    def relays_ack? = payload['relays_ack'] == true
    def error = payload['error']
    def checks = Array(payload['checks'])
    # The in-transaction checks of a finished rehearsal that found a problem (count above 0; never a notice).
    def failed_checks = finished? ? checks.select { |check| check['count'].to_i.positive? && Checks::NOTICES.exclude?(check['key']) } : []
    # True when a failed check counts a swimmer twice (Checks::DUPLICATE_CHECKS).
    def duplicates_detected? = failed_checks.any? { |check| Checks::DUPLICATE_CHECKS.include?(check['key']) }
    def statements = payload['statements'].to_h
    def progress = payload['progress'].to_h
    def meeting_id = payload['meeting_id']

    # The stats of the commit, symbol keys (as Import::Committers::Main#stats; Ops::CommitReport.stat_rows reads them).
    def stats = payload['stats'].to_h.deep_symbolize_keys

    def time(key)
      Time.zone.parse(payload[key].to_s) if payload[key].present?
    rescue ArgumentError
      nil
    end

    # True when the phase files, the staging rows or the DB changed since the request of this finished rehearsal.
    def outdated?
      finished? && payload['inputs_digest'].present? && payload['inputs_digest'] != self.class.inputs_digest(source_path)
    end

    # The SQL text of the rehearsal (nil when none).
    def sql
      stored = Ops.safely { Ops::Snapshot.read(self.class.sql_key(source_path))&.payload.to_h }
      Zlib::Inflate.inflate(Base64.strict_decode64(stored['deflated'])) if stored.to_h['deflated'].present?
    rescue Zlib::Error, ArgumentError
      nil
    end

    # (inside DataFixCommitJob) Claims the queued request, re-runs the guards and the preflight of a commit, then
    # yields itself and an Import::Progress::Ops sink to the block, which returns the DataFix::CommitRunner::Rehearsal
    # stored by #finish!. Never raises: an error closes the rehearsal as failed.
    def perform(job_id: nil)
      return unless status == 'queued'

      claim!(job_id:)

      refusal = gate_refusal
      return refuse!(refusal) if refusal

      finish!(yield(self, Import::Progress::Ops.new(self)))
    rescue StandardError => e
      Rails.logger.error("[DataFix::CommitRehearsal] #{source_path}: #{e.class}: #{e.message}")
      close!('failed', 'error' => "#{e.class}: #{e.message}".truncate(4.kilobytes))
      record_event
    end

    # (Import::Progress::Ops sink)
    def record_progress!(message:, current:, total:)
      payload['progress'] = { 'message' => message, 'current' => current, 'total' => total }
      save!
    end

    # Stores the outcome of DataFix::CommitRunner#call(rehearse: true) and records the ops event.
    def finish!(outcome)
      write_sql(outcome.sql)
      close!(outcome.state, 'stats' => (outcome.stats || {}).to_h.deep_stringify_keys, 'statements' => self.class.count_statements(outcome.sql),
                            'error' => outcome.error_message&.truncate(4.kilobytes), 'first_error_phase' => outcome.first_error_phase,
                            'meeting_id' => outcome.meeting_id, 'checks' => outcome.checks)
      record_event
    end

    def refuse!(message)
      close!('refused', 'error' => message.to_s.truncate(4.kilobytes))
    end

    # { table => { 'insert' => n, 'update' => n, 'delete' => n } } of the statements of +sql+ (one per line start).
    def self.count_statements(sql)
      sql.to_s.scan(STATEMENT_REGEXP).each_with_object({}) do |(verb, table), counts|
        (counts[table] ||= { 'insert' => 0, 'update' => 0, 'delete' => 0 })[VERBS.fetch(verb)] += 1
      end.sort.to_h
    end

    def save!
      Ops.safely { Ops::Snapshot.write!(self.class.key(source_path), payload, source: 'DataFix::CommitRehearsal') }
      self
    end

    private

    # queued -> running (the job is the only writer of a pending rehearsal: the 'pipeline' worker runs one at a time).
    def claim!(job_id:)
      payload.merge!('status' => 'running', 'started_at' => Time.current.utc.iso8601, 'job_id' => job_id)
      save!
    end

    # The refusal message of the guards and the preflight of a commit, or nil.
    def gate_refusal
      guards = DataFix::Guards.check(:commit, acknowledged: drift_ack?)
      return I18n.t('data_fix.commit.job_refused_guard', reason: guards.message) unless guards.allowed?

      pipeline = DataFix::Pipeline.for(source_path, progress: Import::Progress::Null.new, actor: :auto)
      check = Import::CommitPreflight.new(pipeline:, **Import::CommitPreflight.confirmations(payload)).call
      I18n.t('data_fix.commit.job_refused_preflight', errors: check.errors.map { |row| row[:message] || row[:code] }.join(' • ')) unless check.ok?
    end

    def close!(state, attributes = {})
      payload.merge!(attributes.compact).merge!('status' => state, 'finished_at' => Time.current.utc.iso8601)
      payload.delete('progress')
      save!
    end

    def write_sql(sql)
      return if sql.blank?

      Ops.safely do
        Ops::Snapshot.write!(self.class.sql_key(source_path), { 'deflated' => Base64.strict_encode64(Zlib::Deflate.deflate(sql)) },
                             source: 'DataFix::CommitRehearsal')
      end
    end

    def record_event
      Ops.safely do
        Ops.record_event!(
          kind: rehearsed? ? 'datafix.rehearsed' : 'datafix.rehearsal_failed', level: rehearsed? ? 'info' : 'warning', actor: 'operator',
          season_id: Integer(File.basename(File.dirname(source_path)), exception: false), subject_type: 'source', subject_key: source_path,
          data: { 'meeting_id' => meeting_id, 'error' => error&.truncate(500) }.compact,
          link_path: Rails.application.routes.url_helpers.data_fix_commit_summary_path(file_path:)
        )
      end
    end
  end
end
