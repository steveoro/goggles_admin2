# frozen_string_literal: true

module Sources
  #
  # = Sources::PdfsController
  #
  # PDFs tab ('pdfs/<season>'), the page of one PDF (first page of its TXT once extracted, the extraction card and its
  # report, the collapsed legacy scan form, the stored scan result), the extraction (POST extract: a PdfExtractJob on the
  # same 'pipeline' worker, the profile engine) and the legacy scan itself: POST queues a PdfScanJob ('pipeline'
  # worker, priority 10: a queued commit runs first), which extracts the TXT, runs the format parser and stores its
  # outcome in the ops DB (PdfResults::ScanState).
  #
  class PdfsController < BaseController
    # GET /sources/pdfs[?season_id=&focus=]
    def index
      @rows = sources_index.pdfs
    end

    # GET /sources/pdfs/show?path=<pdf>
    # @extracted_lt4: the Data-Fix source of the PDF when the extraction wrote it (the Extract card then extracts again,
    # forced and confirmed); @outdated_lt4: it when an older version of the extraction did (the card says so).
    # @profiles: the layout profiles of the menu.
    def show
      @pdf_path = pdf_path!
      read_states
      read_extracted_lt4
      @profiles = layout_profiles
      @page1 = first_txt_page(@pdf_path.sub_ext('.txt'))
      @format_families = PdfResults::ScanRunner.format_families
    end

    # GET /sources/pdfs/scan_result?path=<pdf> (Turbo frame, reloaded while the scan is queued or running)
    def scan_result
      @pdf_path = pdf_path!
      read_states
      render(layout: false)
    end

    # GET /sources/pdfs/extract_result?path=<pdf> (Turbo frame, reloaded while the extraction is queued or running)
    def extract_result
      @pdf_path = pdf_path!
      read_states
      render(layout: false)
    end

    # POST /sources/pdfs/extract (path, force, rebuild, profile): PdfExtractJob, the profile engine (default path of a
    # result PDF). +profile+: the layout profile of the menu (blank: automatic; no param, as the other Extract again
    # buttons: the last choice made for the PDF).
    def extract
      pdf_path = pdf_path!
      state = PdfResults::ScanState.read(pdf_path)
      if state&.pending?
        flash[:warning] = I18n.t('sources.pdfs.extract.already_queued')
      elsif unknown_profile?
        flash[:warning] = I18n.t('sources.pdfs.extract.unknown_profile', profile: params[:profile])
      else
        queue_extraction(pdf_path, params.key?(:profile) ? params[:profile].presence : state&.forced_profile)
      end
      redirect_to(sources_pdf_path(path: file_guard.relative(pdf_path)), status: :see_other)
    end

    # POST /sources/pdfs/scan (path, ffamily, start_page, end_page, debug)
    def scan
      pdf_path = pdf_path!
      options = scan_options
      if PdfResults::ScanState.read(pdf_path)&.pending?
        flash[:warning] = I18n.t('sources.pdfs.scan.already_queued')
      else
        PdfResults::ScanState.queue!(pdf_path, options)
        PdfScanJob.perform_later(pdf_path: pdf_path.to_s, **options)
        flash[:notice] = I18n.t('sources.pdfs.scan.queued', name: pdf_path.basename)
      end
      redirect_to(sources_pdf_path(path: file_guard.relative(pdf_path)), status: :see_other)
    end

    private

    def queue_extraction(pdf_path, profile)
      force, rebuild = extract_flags
      PdfResults::ScanState.queue!(pdf_path, { force: }.compact_blank, engine: 'profile', forced_profile: profile)
      PdfExtractJob.perform_later(pdf_path: pdf_path.to_s, force:, **{ rebuild: (true if rebuild), profile: }.compact)
      flash[:notice] = I18n.t('sources.pdfs.extract.queued', name: pdf_path.basename)
    end

    def unknown_profile? = params[:profile].present? && layout_profiles.none? { |profile| profile.id == params[:profile] }

    # The shipped layout profiles ([] when a profile file is invalid: the page still opens, on the automatic choice).
    def layout_profiles
      PdfResults::ProfileRegistry.current.all
    rescue PdfResults::Profile::Invalid => e
      Rails.logger.error("[Sources::PdfsController] layout profiles unreadable: #{e.message}")
      []
    end

    # [force, rebuild] of an extraction (rebuild: extract again, then rebuild the Data-Fix steps the new extraction
    # changed, DataFix::PdfRebuild; always forced).
    def extract_flags
      rebuild = ActiveModel::Type::Boolean.new.cast(params[:rebuild]) || false
      [rebuild || ActiveModel::Type::Boolean.new.cast(params[:force]) || false, rebuild]
    end

    # @state: the stored state of the PDF (either engine); @scan: it when it is a legacy scan; @extraction: it when
    # it is an extraction (each card shows its own, the pending refusal looks at @state).
    def read_states
      @state = PdfResults::ScanState.read(@pdf_path)
      @scan = @state if @state&.legacy?
      @extraction = @state if @state&.extraction?
    end

    # Real path of the requested PDF: a .pdf file in 'pdfs/<numeric season>' (raises Refused otherwise).
    def pdf_path!
      path = file_guard.resolve!(params[:path])
      raise Sources::FileGuard::Refused.new(:outside, params[:path]) unless PdfResults::ScanRunner.scannable?(path, root: file_guard.root)

      path
    end

    # @extracted_lt4 (Pathname): the existing output of the PDF when the extraction wrote it (not a crawled file);
    # @outdated_lt4: it when PdfResults::Lt4Writer.outdated? says so. Both nil otherwise.
    def read_extracted_lt4
      lt4 = PdfResults::ExtractionPaths.lt4_path_for(@pdf_path)
      return unless lt4&.file?

      data = JSON.parse(File.read(lt4))
      meta = data.is_a?(Hash) && data['_meta'].is_a?(Hash) ? data['_meta'] : {}
      @extracted_lt4 = lt4 if meta['source'] == PdfResults::Lt4Writer::SOURCE
      @outdated_lt4 = lt4 if PdfResults::Lt4Writer.outdated?(meta)
    rescue JSON::ParserError, SystemCallError
      nil
    end

    def scan_options
      {
        ffamily: params[:ffamily].presence&.then { |name| PdfResults::ScanRunner.format_families.include?(name) ? name : nil },
        start_page: params[:start_page].presence&.to_i, end_page: params[:end_page].presence&.to_i,
        debug: ActiveModel::Type::Boolean.new.cast(params[:debug]) || false
      }.compact
    end

    def first_txt_page(txt_path)
      return unless txt_path.file?

      text = File.open(txt_path, 'rb') { |file| file.read(64 * 1024) }.to_s
      text.force_encoding(Encoding::UTF_8).scrub.split("\f").first
    rescue SystemCallError
      nil
    end
  end
end
