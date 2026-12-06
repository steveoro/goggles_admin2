# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileDraftRun
  #
  # One profile draft of a results PDF, end to end (run by PdfProfileDraftJob): the word geometry of the pages
  # (Geometry::WordSource), the deterministic draft (ProfileDraft), its trial (ProfileTrial); when an LLM engine is
  # asked ('devin' or 'ollama'), its proposal (ProfileAssist) and the trial of that one. The proposal with the higher
  # trial score wins (a tie keeps the draft); the winner is written as YAML (ProfileStore::Emitter) for the review page.
  #
  # Payload (#call, string keys, JSON-friendly: stored by ProfileDraftState):
  #   { 'id', 'engine', 'pages', 'winner' => 'draft' | 'llm', 'yaml' => winner YAML,
  #     'draft' => { 'profile', 'notes', 'trial' => ProfileTrial::Result#to_h, 'seconds' },
  #     'llm' => nil | { 'status', 'message', 'engine', 'model', 'attempts', 'seconds', 'prompt_chars', 'profile', 'trial' } }
  #
  class ProfileDraftRun
    ENGINES = PdfManifests::ClientFactory::ENGINES

    # - pdf_path: the PDF; id: the profile id to propose; engine: 'devin', 'ollama' or 'none' (no LLM);
    # - client: an LLM client (specs); words: the word pages (specs, else read from the PDF).
    def self.call(pdf_path:, id:, engine: 'none', client: nil, words: nil)
      new(pdf_path:, id:, engine:, client:, words:).call
    end

    # A profile id proposed from the PDF file name ('2026-11-15-23°_Trofeo_De_Akker-res.pdf' => 'trofeo_de_akker').
    def self.suggested_id(pdf_path)
      base = File.basename(pdf_path.to_s, '.*').sub(/-res\z/i, '').sub(/\A\d{4}-\d{2}-\d{2}-/, '')
      slug = ActiveSupport::Inflector.transliterate(base).downcase.gsub(/[^a-z0-9]+/, '_').sub(/\A[\d_]+/, '').first(31).sub(/_+\z/, '')
      slug.match?(ProfileStore::ID_FORMAT) ? slug : 'pdf_profile'
    end

    def initialize(pdf_path:, id:, engine:, client:, words:)
      @pdf_path = pdf_path.to_s
      @id = id.to_s
      @engine = ENGINES.include?(engine.to_s) ? engine.to_s : 'none'
      @client = client
      @words = words
    end

    def call
      pages = @words || Geometry::WordSource.call(@pdf_path)
      draft, draft_trial, seconds = timed { draft_and_trial(pages) }
      llm = assist(pages, draft, draft_trial)
      winner = llm && llm[:trial]&.valid? && llm[:trial].score > draft_trial.score ? 'llm' : 'draft'
      profile = winner == 'llm' ? llm[:result].profile : draft.profile
      {
        'id' => @id, 'engine' => @engine, 'pages' => pages.size, 'winner' => winner, 'yaml' => ProfileStore::Emitter.call(profile),
        'draft' => { 'profile' => draft.profile, 'notes' => draft.notes, 'trial' => draft_trial.to_h, 'seconds' => seconds },
        'llm' => llm && llm_payload(llm)
      }
    end

    private

    def draft_and_trial(pages)
      draft = ProfileDraft.call(pages, id: @id)
      [draft, ProfileTrial.call(pages, draft.profile)]
    end

    def assist(pages, draft, draft_trial)
      return if @engine == 'none'

      result = ProfileAssist.call(pages, draft: draft.profile, id: @id, client: @client, engine: @engine, draft_trial:, notes: draft.notes)
      { result:, trial: result.profile && ProfileTrial.call(pages, result.profile) }
    end

    def llm_payload(llm)
      result = llm[:result]
      {
        'status' => result.status.to_s, 'message' => result.message, 'engine' => result.engine, 'model' => result.model,
        'attempts' => result.attempts, 'seconds' => result.seconds, 'prompt_chars' => result.prompt_chars,
        'profile' => result.profile, 'trial' => llm[:trial]&.to_h
      }
    end

    def timed
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      value = yield
      [*value, (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)]
    end
  end
end
