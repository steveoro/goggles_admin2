# frozen_string_literal: true

module Sources
  #
  # = Sources::PdfExtractionReportComponent
  #
  # The report card of the last extraction of a result PDF (PdfResults::ScanState of engine 'profile', written by
  # PdfExtractJob): queued / running (busy marker for the live-frames reload), failed (the error), no profile (the
  # legacy scan stays available; the "Draft a profile" form of P10), exists (the LT4 is there already) or ok: the
  # profile, the counts, the word coverage, the flag counts by code and the first flagged rows of the validation
  # report. "Open in Data-Fix" when an LT4 file
  # was written (or found) and "Extract again" (forced, confirmed: it replaces the file after backing it up).
  #
  class PdfExtractionReportComponent < ViewComponent::Base
    COUNTS = %w[pages events results relays relay_swimmers].freeze

    # - state: the PdfResults::ScanState of the PDF when it is an extraction (nil: never extracted);
    # - relative: the PDF path relative to the data root (the 'path' of the Extract again form);
    # - draft: the PdfResults::ProfileDraftState of the PDF (P10: with no profile, the "Draft a profile" form, and the
    #   link to the profile review once a draft exists).
    def initialize(state:, relative:, draft: nil)
      super()
      @state = state
      @relative = relative
      @draft = draft
    end

    protected

    def pending? = @state&.pending?

    # P11b: the extraction was queued by the automatic result-PDF extraction (SeasonBoard::PdfExtractPlanner).
    def automatic? = @state&.auto? || false

    def outcome
      return if @state.nil? || pending?

      @state.failed? ? 'failed' : (@state.outcome || 'failed')
    end

    def status_class = @state ? "text-bg-#{@state.tone}" : 'text-bg-secondary'

    def status_text = @state ? @state.label : t('sources.pdfs.extract.states.none')

    def time_text
      time = @state&.finished_at || @state&.started_at || @state&.queued_at
      time ? l(time.localtime, format: :short) : nil
    end

    def report = @state&.report || {}

    def counts
      COUNTS.filter_map { |key| [key, report[key]] if report.key?(key) }
    end

    def coverage
      overall = report.dig('coverage', 'overall')
      overall && number_to_percentage(overall.to_f * 100, precision: 1)
    end

    def worst_page
      worst = report.dig('coverage', 'worst_page')
      worst && { page: worst['page'], ratio: number_to_percentage(worst['ratio'].to_f * 100, precision: 1) }
    end

    # [label, count] of every flag code (the flag with the most occurrences first).
    def flag_counts
      (report['flags'] || {}).sort_by { |code, count| [-count.to_i, code] }.map { |code, count| [flag_label(code), count] }
    end

    def flagged = Array(report['flagged'])

    def flag_label(code)
      t("sources.pdfs.extract.flags.#{code}", default: code.to_s.humanize)
    end

    def severity_class(row) = row['severity'] == 'error' ? 'text-bg-danger' : 'text-bg-warning'

    def lt4_exists? = @state&.lt4_path.present? && File.file?(@state.lt4_path)

    def lt4_name = File.basename(@state.lt4_path.to_s)

    def data_fix_path
      helpers.review_sessions_path(file_path: @state.lt4_path, phase_v2: 1) if @state&.lt4_written? && lt4_exists?
    end
  end
end
