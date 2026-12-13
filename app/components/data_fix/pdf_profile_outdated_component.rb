# frozen_string_literal: true

module DataFix
  #
  # = DataFix::PdfProfileOutdatedComponent
  #
  # The notice of a Data-Fix source extracted from its result PDF by an older version of its layout profile (a profile
  # fixed since, PdfResults::ProfileStaleness): names the profile and both versions and offers **Extract again with vN
  # and rebuild** (POST /sources/pdfs/extract with rebuild: a forced PdfExtractJob, then DataFix::PdfRebuild discards and
  # rebuilds only the steps whose data the new extraction changes, with the steps built on them). Its confirmation
  # lists the steps holding edits as "may be discarded" (which ones change is only known after the extraction).
  # Shown below the Data-Fix stepper on every step and on the Sources PDF page.
  #
  # Renders nothing unless the source is in 'results.new/<season>' and outdated (a committed source, in
  # 'results.done', is never offered). While an extraction of the PDF is queued or running it says so instead of
  # offering it again; when the PDF is not in 'pdfs/<season>' of the Sources data root it says where it is expected.
  #
  class PdfProfileOutdatedComponent < ViewComponent::Base
    # - source_path: the Data-Fix source ('results.new/<season>/<base>-lt4.json');
    # - id: DOM id of the alert (the button gets 'btn-<id>');
    # - data_root: the Sources data root (default Sources.data_root), which the Sources routes resolve paths against;
    # - edited_phases: the steps holding edits (default: read from the phase files).
    def initialize(source_path:, id: 'data-fix-pdf-profile-outdated', data_root: Sources.data_root, edited_phases: nil)
      super()
      @source_path = source_path.to_s
      @id = id
      @data_root = data_root
      @edited_phases = edited_phases
    end

    def render? = entry.present?

    protected

    attr_reader :id

    # The PdfResults::ProfileStaleness::Entry of the source (nil when current, or not in 'results.new').
    def entry
      return @entry if defined?(@entry)

      in_results_new = @source_path.present? &&
                       PdfResults::ExtractionPaths.season_folder(Pathname.new(@source_path), PdfResults::Extraction::OUTPUT_FOLDER).present?
      @entry = in_results_new ? PdfResults::ProfileStaleness.entry_for(@source_path) : nil
    rescue StandardError => e
      # (never breaks the Data-Fix page it is part of)
      Rails.logger.warn("[DataFix::PdfProfileOutdatedComponent] #{File.basename(@source_path)}: #{e.class}: #{e.message}")
      @entry = nil
    end

    def pdf_path = @pdf_path ||= Pathname.new(entry.pdf_path.to_s)

    def pdf_name = pdf_path.basename.to_s

    def season_id = pdf_path.dirname.basename.to_s

    # The PDF path relative to the data root (the 'path' param of the Sources PDF routes), nil when the PDF is missing
    # or outside the data root.
    def relative
      return @relative if defined?(@relative)

      @relative = begin
        guard = Sources::FileGuard.new(root: @data_root)
        pdf_path.file? ? guard.relative(guard.resolve!(pdf_path.to_s)) : nil
      rescue Sources::FileGuard::Refused
        nil
      end
    end

    def pending? = PdfResults::ScanState.read(pdf_path)&.pending? || false

    def confirm_text
      edited = edited_phases
      text = t('data_fix.pdf_profile_outdated.confirm', name: pdf_name, to: entry.to_version)
      edited.any? ? "#{text} #{t('data_fix.pdf_profile_outdated.edited', phases: edited.join(', '))}" : text
    end

    def edited_phases
      @edited_phases ||= begin
        pipeline = DataFix::Pipeline.for(@source_path, progress: Import::Progress::Null.new)
        DataFix::Pipeline::PHASES.select { |phase| pipeline.edited?(phase) }
      rescue StandardError
        []
      end
    end
  end
end
