# frozen_string_literal: true

require 'digest'

module PdfResults
  #
  # = PdfResults::ProfileDraftState
  #
  # The last profile draft of a results PDF (PdfProfileDraftJob), stored in the ops DB (Ops::Snapshot
  # 'pdf_profile_draft:<sha1 of the PDF path>', kept apart from the scan / extraction state of ScanState): queued by
  # Sources::PdfProfilesController, then running / done / failed, with the outcome of ProfileDraftRun (see its payload:
  # the proposed id, the engine asked, the draft and the LLM proposal with their trials, the winner and its YAML).
  #
  # Without the ops DB nothing is stored (the job still runs; the review page shows no draft).
  #
  class ProfileDraftState
    KEY_PREFIX = 'pdf_profile_draft:'
    STATUSES = %w[queued running done failed].freeze
    # A queued or running draft older than this is considered dead (a killed worker): it no longer blocks a new one.
    STALE_AFTER = 1.hour

    attr_reader :payload, :taken_at

    def self.key(pdf_path) = "#{KEY_PREFIX}#{Digest::SHA1.hexdigest(pdf_path.to_s)}"

    # The stored state of the PDF, or nil.
    def self.read(pdf_path)
      row = Ops.safely { Ops.available? ? Ops::Snapshot.read(key(pdf_path)) : nil }
      row&.payload.is_a?(Hash) ? new(row.payload, taken_at: row.taken_at) : nil
    end

    # Records a queued draft (+engine+: 'devin', 'ollama' or 'none'; +id+: the proposed profile id).
    def self.queue!(pdf_path, engine:, id:)
      write!(pdf_path, 'status' => 'queued', 'engine' => engine.to_s, 'id' => id.to_s, 'queued_at' => Time.current.iso8601)
    end

    def self.start!(pdf_path, engine:, id:)
      previous = read(pdf_path)&.payload || {}
      write!(pdf_path, previous.slice('queued_at').merge('status' => 'running', 'engine' => engine.to_s, 'id' => id.to_s,
                                                         'started_at' => Time.current.iso8601))
    end

    # Stores the outcome (the payload of ProfileDraftRun).
    def self.finish!(pdf_path, outcome)
      update!(pdf_path, outcome.merge('status' => 'done', 'finished_at' => Time.current.iso8601, 'error' => nil))
    end

    def self.fail!(pdf_path, message)
      update!(pdf_path, 'status' => 'failed', 'finished_at' => Time.current.iso8601, 'error' => message.to_s.truncate(500))
    end

    def self.update!(pdf_path, attributes)
      write!(pdf_path, (read(pdf_path)&.payload || {}).merge(attributes))
    end
    private_class_method :update!

    def self.write!(pdf_path, payload)
      Ops.safely do
        Ops::Snapshot.write!(key(pdf_path), payload.merge('pdf_path' => pdf_path.to_s), source: 'PdfProfileDraftJob') if Ops.available?
      end
    end
    private_class_method :write!

    def initialize(payload, taken_at: nil)
      @payload = payload
      @taken_at = taken_at
    end

    def status = payload['status'].to_s
    STATUSES.each { |name| define_method(:"#{name}?") { status == name } }

    # Queued or running, and not stale.
    def pending?
      return false unless queued? || running?

      since = time('started_at') || time('queued_at')
      since.nil? || since > STALE_AFTER.ago
    end

    def engine = payload['engine'].presence || 'none'
    def id = payload['id'].presence
    def error = payload['error'].presence
    def winner = payload['winner'].presence
    def yaml = payload['yaml'].to_s
    def draft = payload['draft'].is_a?(Hash) ? payload['draft'] : {}
    def llm = payload['llm'].is_a?(Hash) ? payload['llm'] : nil

    # The trial summary (ProfileTrial::Result#to_h) of the winner.
    def trial = (winner == 'llm' ? llm&.dig('trial') : draft['trial']) || {}

    def finished_at = time('finished_at')
    def queued_at = time('queued_at')

    private

    def time(key)
      payload[key].present? ? Time.zone.parse(payload[key]) : nil
    rescue ArgumentError
      nil
    end
  end
end
