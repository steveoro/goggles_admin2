# frozen_string_literal: true

module Sources
  #
  # = Sources::PdfProfilesController
  #
  # The layout profile review of a result PDF that no profile matches (Sources > PDFs > PDF page, after an extraction
  # ended 'no_profile', or the inbox item PdfNeedsProfile):
  # - POST draft: queues a PdfProfileDraftJob (operator click) with the engine chosen (devin / ollama / none);
  # - GET show: the review page: the proposal of the last draft (PdfResults::ProfileDraftState) as editable YAML, its
  #   trial summary (pages, records vs anchors, coverage, flags, unknown lines) and the first records read; after a
  #   save ('saved' param) the stored file and the Extract button;
  # - POST try: runs PdfResults::ProfileTrial on the edited YAML (the real extraction, nothing written) and shows it
  #   in the editor frame;
  # - POST save: PdfResults::ProfileStore.save! (profiles/<id>.yml, validated, never over an existing id unless its
  #   version is raised and "replace" is ticked).
  # The 'id' field replaces the id of the YAML text.
  #
  class PdfProfilesController < BaseController
    ENGINES = (PdfManifests::ClientFactory::ENGINES + %w[none]).freeze

    helper_method :relative_pdf

    # GET /sources/pdfs/profile?path=<pdf>[&saved=<id>]
    def show
      @pdf_path = pdf_path!
      @state = PdfResults::ProfileDraftState.read(@pdf_path)
      @saved = saved_id
      @yaml = shown_yaml
      @trial = @state&.trial.presence unless @saved
      @profile_id = @saved || yaml_id(@yaml) || @state&.id
    end

    # GET /sources/pdfs/profile/status?path=<pdf>[&reload=1] (Turbo frame, reloaded while the draft is queued or running)
    def status
      @pdf_path = pdf_path!
      @state = PdfResults::ProfileDraftState.read(@pdf_path)
      render(layout: false)
    end

    # POST /sources/pdfs/profile/draft (path, engine)
    def create
      pdf_path = pdf_path!
      engine = ENGINES.include?(params[:engine].to_s) ? params[:engine].to_s : 'none'
      if PdfResults::ProfileDraftState.read(pdf_path)&.pending?
        flash[:warning] = I18n.t('sources.pdf_profiles.draft.already_queued')
      else
        id = PdfResults::ProfileDraftRun.suggested_id(pdf_path)
        PdfResults::ProfileDraftState.queue!(pdf_path, engine:, id:)
        PdfProfileDraftJob.perform_later(pdf_path: pdf_path.to_s, engine:, id:)
        flash[:notice] = I18n.t('sources.pdf_profiles.draft.queued', name: pdf_path.basename)
      end
      redirect_to(sources_pdf_profile_path(path: file_guard.relative(pdf_path)), status: :see_other)
    end

    # POST /sources/pdfs/profile/try (path, id, yaml): the editor frame with the trial of the edited profile
    def try
      @pdf_path = pdf_path!
      @state = PdfResults::ProfileDraftState.read(@pdf_path)
      @yaml = params[:yaml].to_s
      @profile_id = params[:id].presence || yaml_id(@yaml)
      @trial = edited_trial
      @tried = true
      render(:show, status: @trial['valid'] ? :ok : :unprocessable_content)
    end

    # POST /sources/pdfs/profile/save (path, id, yaml, overwrite)
    def save
      pdf_path = pdf_path!
      saved = PdfResults::ProfileStore.save!(edited_profile, overwrite: params[:overwrite] == '1', source: pdf_path.basename.to_s)
      flash[:notice] = I18n.t('sources.pdf_profiles.save.saved', id: saved.id, file: File.basename(saved.path))
      redirect_to(sources_pdf_profile_path(path: file_guard.relative(pdf_path), saved: saved.id), status: :see_other)
    rescue PdfResults::ProfileStore::Refused, PdfResults::Profile::Invalid => e
      refused_save(pdf_path, e)
    end

    private

    def relative_pdf = file_guard.relative(@pdf_path)

    # Real path of the requested PDF: a .pdf file in 'pdfs/<numeric season>' (raises Refused otherwise).
    def pdf_path!
      path = file_guard.resolve!(params[:path])
      raise Sources::FileGuard::Refused.new(:outside, params[:path]) unless PdfResults::ScanRunner.scannable?(path, root: file_guard.root)

      path
    end

    # The edited profile Hash: the YAML text with the id of the 'id' field (raises ProfileStore::Refused on bad YAML).
    def edited_profile
      hash = PdfResults::ProfileStore.parse(params[:yaml].to_s)
      hash['id'] = params[:id].to_s.strip if params[:id].present?
      hash
    end

    # The trial summary (ProfileTrial::Result#to_h) of the edited profile on the pages of the PDF.
    def edited_trial
      PdfResults::ProfileTrial.call(PdfResults::Geometry::WordSource.call(@pdf_path.to_s), edited_profile).to_h
    rescue PdfResults::ProfileStore::Refused => e
      { 'valid' => false, 'error' => e.message }
    end

    # The 'saved' param when it names a stored profile file.
    def saved_id
      id = params[:saved].to_s
      id if id.match?(PdfResults::ProfileStore::ID_FORMAT) && File.file?(profile_file(id))
    end

    def saved_text(id) = File.read(profile_file(id))

    # The YAML of the editor: the profile just saved, else the proposal of the last draft.
    def shown_yaml = (@saved && saved_text(@saved)) || @state&.yaml.presence

    def profile_file(id) = File.join(PdfResults::ProfileRegistry::DIRECTORY, "#{id}.yml")

    def yaml_id(text)
      text.present? ? PdfResults::ProfileStore.parse(text)['id'].presence : nil
    rescue PdfResults::ProfileStore::Refused
      nil
    end

    def refused_save(pdf_path, error)
      @pdf_path = pdf_path
      @state = PdfResults::ProfileDraftState.read(@pdf_path)
      @yaml = params[:yaml].to_s
      @profile_id = params[:id].presence || yaml_id(@yaml)
      @save_error = error.message
      @overwrite_offered = error.is_a?(PdfResults::ProfileStore::Refused) && %i[exists version].include?(error.reason)
      render(:show, status: :unprocessable_content)
    end
  end
end
