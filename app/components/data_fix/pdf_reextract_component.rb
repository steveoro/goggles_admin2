# frozen_string_literal: true

module DataFix
  #
  # = DataFix::PdfReextractComponent
  #
  # The way out of a Data-Fix source extracted from its result PDF by an older version of the extraction (commit
  # preflight error 'pdf_extraction_outdated', also the Phase 5 verdict issue 'preflight_pdf_extraction_outdated'):
  # names the PDF and offers **Extract the PDF again** (POST /sources/pdfs/extract with force: a PdfExtractJob on the
  # 'pipeline' queue replaces the source after backing it up, and its phase files turn stale) next to a link to the PDF
  # page, where the extraction card follows the job and then opens Data-Fix. Shown on the commit summary (preflight card)
  # and on Step 5 (below the stepper).
  #
  # The caller renders it only when that issue is reported: nothing is read from the source here. The PDF is found by
  # the naming convention of the extraction (PdfResults::ExtractionPaths.pdf_path_for); when it is not in
  # 'pdfs/<season>' of the Sources data root the component says where it is expected and links the Sources PDFs tab
  # instead. Renders nothing for a source that is not named and placed like an extraction output.
  #
  class PdfReextractComponent < ViewComponent::Base
    # - source_path: the Data-Fix source ('results.new/<season>/<base>-lt4.json');
    # - id: DOM id of the alert (the button gets 'btn-<id>');
    # - data_root: the Sources data root (default Sources.data_root), which the Sources routes resolve paths against.
    def initialize(source_path:, id: 'data-fix-pdf-reextract', data_root: Sources.data_root)
      super()
      @source_path = source_path
      @id = id
      @data_root = data_root
    end

    def render? = @source_path.present? && pdf_path.present?

    protected

    attr_reader :id

    # The expected PDF (Pathname, may be missing).
    def pdf_path = @pdf_path ||= PdfResults::ExtractionPaths.pdf_path_for(@source_path)

    def pdf_name = pdf_path.basename.to_s

    def season_id = pdf_path.dirname.basename.to_s

    # The PDF path relative to the data root (the 'path' param of the Sources PDF routes), nil when the PDF is missing
    # or outside the data root.
    def relative
      return @relative if defined?(@relative)

      @relative = begin
        guard = Sources::FileGuard.new(root: @data_root)
        guard.relative(guard.resolve!(pdf_path.to_s))
      rescue Sources::FileGuard::Refused
        nil
      end
    end
  end
end
