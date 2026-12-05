# frozen_string_literal: true

module Sources
  #
  # = Sources::PdfProfileDraftFormComponent
  #
  # The "Draft a profile" form of a result PDF that no layout profile matches (PDF page, profile review page): the
  # engine (Devin CLI, local Ollama, or none: the deterministic draft only; an engine whose executable is not installed
  # is disabled; the default is PdfManifests::ClientFactory.default_engine when installed) and the submit button, which
  # queues a PdfProfileDraftJob (Sources::PdfProfilesController#create). Nothing is saved by the job.
  #
  class PdfProfileDraftFormComponent < ViewComponent::Base
    ENGINES = %w[devin ollama none].freeze

    # - relative: the PDF path relative to the data root; busy: a draft is queued or running (button disabled);
    # - again: a draft exists already (the button reads "Draft again");
    # - installed: { 'devin' => bool, 'ollama' => bool } (nil: checked with the clients' installed?).
    def initialize(relative:, busy: false, again: false, installed: nil)
      super()
      @relative = relative
      @busy = busy
      @again = again
      @installed = installed
    end

    protected

    def installed
      @installed ||= {
        'devin' => PdfManifests::DevinClient.installed?, 'ollama' => PdfManifests::OllamaClient.installed?
      }
    end

    def installed?(engine) = engine == 'none' || installed[engine] == true

    def selected
      default = PdfManifests::ClientFactory.default_engine.to_s
      installed?(default) && ENGINES.include?(default) ? default : 'none'
    end

    def engine_options
      ENGINES.map do |engine|
        label = t("sources.pdf_profiles.draft.engines.#{engine}")
        label = t('sources.pdf_profiles.draft.not_installed', engine: label) unless installed?(engine)
        [label, engine, { disabled: !installed?(engine) }]
      end
    end

    def submit_label = t(@again ? 'sources.pdf_profiles.draft.again' : 'sources.pdf_profiles.draft.submit')
  end
end
