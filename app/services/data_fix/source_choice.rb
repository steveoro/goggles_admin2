# frozen_string_literal: true

module DataFix
  #
  # = DataFix::SourceChoice
  #
  # 0.20.31: the source rule of a Season board row holding a provider crawl (FICR, Go&Swim) linked by its FIN event id
  # and no FIN results crawl (docs/plans/ficr-crawl-fallback-design.md, K6): the result PDF stays the source when it is
  # read well, the crawl stands in when the PDF cannot be read and its provider passed the parity measure
  # (DataFix::CrawlParity). One place, used by the board, the planner and Data-Fix.
  #
  # .call(readings:, crawl:) → nil without a crawl, else a Choice:
  # - :pdf, :pdf_ok            a reading ended ok with no validation error (an unknown error count counts as none:
  #                            the PDF stays first when its report cannot be read);
  # - :none, :pdf_unread       a PDF of the row is not read yet: nothing is prepared by itself ("Read the PDF" or
  #                            "Use the crawl" is the operator's click);
  # - :crawl, :pdf_errors / :pdf_failed / :pdf_no_profile / :no_pdf
  #                            every reading is bad (validation errors, failed, no layout profile) or the row has no
  #                            PDF, and the crawl's provider passed;
  # - :none, :crawl_unverified the same, but the provider did not pass: the crawl is offered, not chosen.
  #
  module SourceChoice
    # A reading of a result PDF of the row: status :unread, :ok, :no_profile or :failed; errors: the validation error
    # count of an ok reading (nil when unknown); lt4_path: the LT4 an ok reading wrote (or nil).
    Reading = Data.define(:pdf_path, :status, :errors, :lt4_path) do
      def good? = status == :ok && errors.to_i.zero?
    end

    # pdf_lt4_path: the LT4 of the good reading (:pdf only); pdf_checked: its error count is known (false for an LT4
    # on disk without its extraction: the PDF stays first, but a crawl in review is not switched to it by itself).
    Choice = Data.define(:source, :reason, :pdf_path, :crawl_path, :provider, :pdf_lt4_path, :pdf_checked) do
      def initialize(pdf_lt4_path: nil, pdf_checked: false, **) = super

      def pdf? = source == :pdf
      def crawl? = source == :crawl
      def none? = source == :none
      # The file the row prepares: the PDF's LT4 for :pdf, the crawl otherwise (prepared by itself only for :crawl).
      def results_path = pdf? ? pdf_lt4_path : crawl_path

      # The Phase 1 record ('_meta.source_choice'): String keys, file names only.
      def to_meta
        { 'source' => source.to_s, 'reason' => reason.to_s, 'pdf' => pdf_path && File.basename(pdf_path),
          'crawl' => crawl_path && File.basename(crawl_path), 'provider' => provider }
      end
    end

    # A crawl the rule weighs (a SeasonBoard::DiskIndex::Source answers the same).
    Crawl = Data.define(:lt4_path, :lt2_path, :provider)

    # The reasons of a bad reading, the most telling first (a reading with errors was read, a failed one was tried).
    BAD_REASONS = { errors: :pdf_errors, failed: :pdf_failed, no_profile: :pdf_no_profile }.freeze

    module_function

    def call(readings:, crawl:)
      return nil unless crawl

      readings = Array(readings)
      crawl_path = crawl.lt4_path || crawl.lt2_path
      choice = ->(source, reason, reading = nil) { Choice.new(source:, reason:, pdf_path: reading&.pdf_path, crawl_path:, provider: crawl.provider) }
      if (good = readings.find(&:good?)) then choice.call(:pdf, :pdf_ok, good).with(pdf_lt4_path: good.lt4_path, pdf_checked: !good.errors.nil?)
      elsif (unread = readings.find { |reading| reading.status == :unread }) then choice.call(:none, :pdf_unread, unread)
      else
        reason, bad = bad_reason(readings)
        CrawlParity.passed?(crawl.provider, kind: :individual) ? choice.call(:crawl, reason, bad) : choice.call(:none, :crawl_unverified, bad)
      end
    end

    # [reason, reading] of the bad readings (:no_pdf without any).
    def bad_reason(readings)
      BAD_REASONS.each do |kind, reason|
        reading = readings.find { |item| item.status == (kind == :errors ? :ok : kind) }
        return [reason, reading] if reading
      end
      [:no_pdf, nil]
    end
  end
end
