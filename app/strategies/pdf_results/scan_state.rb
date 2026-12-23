# frozen_string_literal: true

require 'digest'

module PdfResults
  #
  # = PdfResults::ScanState
  #
  # The last scan of a results PDF, stored in the ops DB (Ops::Snapshot 'pdf_scan:<sha1 of the PDF path>', never in
  # Rails.cache): queued by Sources::PdfsController, then running / done / failed as PdfScanJob goes, with the scan
  # outcome (ScanRunner::Result: the checked formats, page count, last parsed page, format found, JSON path, log path).
  #
  # The same state serves the two engines of a PDF page (key 'engine'): 'legacy' (the format scan above, also any
  # state stored before the profile engine existed: no 'engine' key) and 'profile' (PdfExtractJob, the extraction of
  # PdfResults::Extraction: 'outcome' ok / exists / no_profile / failed, 'profile', 'lt4_path', 'message' and the
  # validation 'report'). A new queue!/start! drops the fields of the other engine, so the legacy readers
  # (full_parse?, label, ...) never see an extraction's data; a legacy scan and an extraction of the same PDF share
  # the pending refusal.
  #
  # Without the ops DB nothing is stored (the scan still runs; the page shows no result).
  #
  # P11b (automatic extraction, SeasonBoard::PdfExtractPlanner), additive keys: 'origin' ('auto' for an extraction
  # queued by the planner; absent for the operator's), kept from queue! to the end; 'file' (the PDF size and mtime when
  # the job started, .file_signature), so a settled outcome can be told from a newer copy of the PDF; 'refused' (the
  # code of an automatic run that never started: switch off, DB restore, failed enqueue), which is no outcome.
  #
  # 0.20.57: 'forced_profile', the layout profile the operator chose for the PDF (absent: recognised from its pages). Every
  # later run keeps it (Extract again, the rebuild of an outdated source, an automatic run, also over a legacy scan)
  # until another choice: queue! and start! take +forced_profile+ (a profile id, nil for the automatic choice, KEEP).
  #
  class ScanState # rubocop:disable Metrics/ClassLength
    KEY_PREFIX = 'pdf_scan:'
    STATUSES = %w[queued running done failed].freeze
    ENGINES = %w[legacy profile].freeze
    OUTCOMES = %w[ok exists no_profile failed].freeze
    # A queued or running scan older than this is considered dead (a killed worker): it no longer blocks a new one.
    STALE_AFTER = 3.hours
    # The +forced_profile+ of a run that chooses none: the stored one stays.
    KEEP = :keep

    attr_reader :payload, :taken_at

    def self.key(pdf_path) = "#{KEY_PREFIX}#{Digest::SHA1.hexdigest(pdf_path.to_s)}"

    # The stored state of the PDF (a ScanState), or nil.
    def self.read(pdf_path)
      row = Ops.safely { Ops.available? ? Ops::Snapshot.read(key(pdf_path)) : nil }
      row&.payload.is_a?(Hash) ? new(row.payload, taken_at: row.taken_at) : nil
    end

    # Records a queued scan or extraction (with its options); +engine+: 'legacy' or 'profile'; +origin+: 'auto' for an
    # automatic extraction (nil: the operator's, no key written); +forced_profile+: see the class notes.
    def self.queue!(pdf_path, options = {}, engine: 'legacy', origin: nil, forced_profile: KEEP)
      write!(pdf_path, { 'status' => 'queued', 'engine' => engine.to_s, 'queued_at' => Time.current.iso8601, 'options' => options.stringify_keys,
                         'origin' => origin.presence&.to_s, 'forced_profile' => forced_profile_for(pdf_path, forced_profile) }.compact)
    end

    # The job starts (the engine and origin of the queued state are kept; +engine+ / +origin+ name them when nothing was
    # queued). Records the PDF signature ('file').
    def self.start!(pdf_path, options = {}, engine: nil, origin: nil, forced_profile: KEEP)
      previous = read(pdf_path)&.payload || {}
      write!(pdf_path, previous.slice('queued_at').merge('status' => 'running', 'started_at' => Time.current.iso8601,
                                                         'engine' => (engine || previous['engine'] || 'legacy').to_s,
                                                         'options' => options.stringify_keys, 'origin' => (origin.presence || previous['origin'])&.to_s,
                                                         'file' => file_signature(pdf_path),
                                                         'forced_profile' => forced_profile_for(pdf_path, forced_profile)).compact)
    end

    # The profile id to store for a +choice+ (KEEP: the stored one), or nil.
    def self.forced_profile_for(pdf_path, choice) = choice == KEEP ? read(pdf_path)&.forced_profile : choice.presence&.to_s
    private_class_method :forced_profile_for

    # An automatic extraction that never ran (+reason+: a code such as 'automation_paused'): failed, with its message as
    # error and the 'refused' code, so the planner does not take it for an outcome.
    def self.refuse!(pdf_path, reason, message)
      update!(pdf_path, 'status' => 'failed', 'engine' => 'profile', 'finished_at' => Time.current.iso8601, 'refused' => reason.to_s,
                        'error' => message.to_s.truncate(500))
    end

    # { 'size' => bytes, 'mtime' => epoch seconds } of the PDF, or nil when it cannot be read.
    def self.file_signature(pdf_path)
      stat = File.stat(pdf_path.to_s)
      { 'size' => stat.size, 'mtime' => stat.mtime.to_i }
    rescue SystemCallError
      nil
    end

    # Stores the outcome of an extraction (a PdfResults::Extraction::Result): 'done' for ok / exists / no_profile,
    # 'failed' (with the message as error) for a failed one.
    def self.finish_extraction!(pdf_path, result)
      failed = result.status.to_s == 'failed'
      update!(pdf_path, 'status' => failed ? 'failed' : 'done', 'engine' => 'profile', 'finished_at' => Time.current.iso8601,
                        'error' => failed ? result.message.to_s.truncate(500) : nil, 'outcome' => result.status.to_s,
                        'message' => result.message.to_s.truncate(500), 'profile' => result.profile_id || result.report&.dig('profile'),
                        'lt4_path' => result.lt4_path, 'report' => result.report && plain(result.report))
    end

    # Stores the outcome (a ScanRunner::Result).
    def self.finish!(pdf_path, result)
      update!(pdf_path, 'status' => 'done', 'finished_at' => Time.current.iso8601, 'error' => nil,
                        'checked_formats' => plain(result.checked_formats), 'page_count' => result.page_count,
                        'last_index' => result.last_index, 'result_format_type' => result.result_format_type,
                        'last_valid_scan' => plain(result.last_valid_scan), 'json_path' => result.json_path,
                        'log_path' => result.log_path, 'txt_path' => result.txt_path, 'season_id' => result.season_id)
    end

    def self.fail!(pdf_path, message, log_path: nil)
      update!(pdf_path, 'status' => 'failed', 'finished_at' => Time.current.iso8601, 'error' => message.to_s.truncate(500),
                        'log_path' => log_path)
    end

    def self.update!(pdf_path, attributes)
      write!(pdf_path, (read(pdf_path)&.payload || {}).merge(attributes))
    end
    private_class_method :update!

    def self.write!(pdf_path, payload)
      Ops.safely do
        if Ops.available?
          Ops::Snapshot.write!(key(pdf_path), payload.merge('pdf_path' => pdf_path.to_s),
                               source: payload['engine'] == 'profile' ? 'PdfExtractJob' : 'PdfScanJob')
        end
      end
    end
    private_class_method :write!

    # JSON-native copy (String keys) of a parser Hash.
    def self.plain(value)
      JSON.parse(value.to_h.to_json)
    end
    private_class_method :plain

    def initialize(payload, taken_at: nil)
      @payload = payload
      @taken_at = taken_at
    end

    def status = payload['status'].to_s

    # The engine that wrote the state: 'profile' (an extraction) or 'legacy' (the format scan, also the old states).
    def engine = payload['engine'].presence || 'legacy'
    def extraction? = engine == 'profile'
    def legacy? = !extraction?
    # Extraction readers (nil / empty on a legacy state).
    def outcome = payload['outcome'].presence
    def profile = payload['profile'].presence
    def forced_profile = payload['forced_profile'].presence
    def lt4_path = payload['lt4_path'].presence
    def message = payload['message'].presence
    def report = payload['report'].is_a?(Hash) ? payload['report'] : nil
    def no_profile? = extraction? && outcome == 'no_profile'
    # The LT4 file exists on disk after an extraction that wrote or found it.
    def lt4_written? = extraction? && %w[ok exists].include?(outcome) && lt4_path.present?
    # P11b readers: 'auto' (queued by the planner) or 'operator'; the PDF signature recorded at the start (or nil); the
    # code of an automatic run that never started (or nil).
    def origin = payload['origin'].presence || 'operator'
    def auto? = origin == 'auto'
    def file = payload['file'].is_a?(Hash) ? payload['file'] : nil
    def refused = payload['refused'].presence
    def refused? = refused.present?

    STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

    # Queued or running, and not stale.
    def pending?
      return false unless queued? || running?

      since = time(running? ? 'started_at' : 'queued_at') || taken_at
      since.present? && since > STALE_AFTER.ago
    end

    def stale? = (queued? || running?) && !pending?

    def full_parse? = legacy? && done? && result_format_type.present? && last_index.to_i >= page_count.to_i

    def result_format_type = payload['result_format_type'].presence
    def page_count = payload['page_count'].to_i
    def last_index = payload['last_index'].to_i
    def checked_formats = payload['checked_formats'].is_a?(Hash) ? payload['checked_formats'] : {}
    def last_valid_scan = payload['last_valid_scan'].is_a?(Hash) ? payload['last_valid_scan'] : {}
    def json_path = payload['json_path'].presence
    def log_path = payload['log_path'].presence
    def error = payload['error'].presence
    def options = payload['options'].is_a?(Hash) ? payload['options'] : {}

    def queued_at = time('queued_at')
    def started_at = time('started_at')
    def finished_at = time('finished_at')

    # Full status text ("Parsed: 3-finlazio, 12/12 pages", "No format matched at page 3 of 12", ...).
    def label
      return I18n.t('sources.pdfs.scan.states.stale') if stale?
      return extraction_label if extraction?
      return I18n.t("sources.pdfs.scan.states.#{status}") if queued? || running?
      return I18n.t('sources.pdfs.scan.states.failed_with', error: error.to_s.truncate(120)) if failed?
      return I18n.t('sources.pdfs.scan.states.parsed', family: result_format_type, count: page_count) if full_parse?

      I18n.t('sources.pdfs.scan.states.stopped', page: last_index + 1, count: page_count)
    end

    # Badge text of the PDFs tab.
    def short_label
      return extraction_short_label if extraction?
      return I18n.t('sources.pdfs.scan.badges.parsed') if full_parse?
      return I18n.t('sources.pdfs.scan.badges.stopped') if done?

      I18n.t("sources.pdfs.scan.badges.#{stale? ? 'stale' : status}")
    end

    # Bootstrap tone of the badge.
    def tone
      return extraction_tone if extraction?
      return 'success' if full_parse?
      return 'info' if pending?

      done? ? 'warning' : 'danger'
    end

    private

    def extraction_label
      return I18n.t("sources.pdfs.extract.states.#{status}") if queued? || running?
      return I18n.t('sources.pdfs.extract.states.failed_with', error: error.to_s.truncate(120)) if failed? || outcome == 'failed'

      I18n.t("sources.pdfs.extract.states.#{outcome || 'ok'}", profile: profile.to_s)
    end

    def extraction_short_label
      return I18n.t("sources.pdfs.extract.badges.#{stale? ? 'stale' : status}") if queued? || running? || stale?
      return I18n.t('sources.pdfs.extract.badges.failed') if failed? || outcome == 'failed'

      I18n.t("sources.pdfs.extract.badges.#{outcome || 'ok'}")
    end

    def extraction_tone
      return 'info' if pending?
      return 'danger' if failed? || stale? || outcome == 'failed'

      { 'ok' => 'success', 'exists' => 'success', 'no_profile' => 'warning' }.fetch(outcome.to_s, 'secondary')
    end

    def time(key)
      value = payload[key]
      value.present? ? Time.zone.parse(value.to_s) : nil
    rescue ArgumentError
      nil
    end
  end
end
