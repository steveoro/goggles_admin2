# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileAssist
  #
  # Asks an LLM (PdfManifests::ClientFactory: 'devin' CLI by default, local Ollama optional) to improve the
  # deterministic draft of a layout profile. The model only proposes a profile: its answer is a JSON object validated by
  # Profile.from_hash (closed schema, regexps compiled with a timeout, nothing evaluated) and judged afterwards by
  # running the real extraction (ProfileTrial). Rows are never transcribed by the model.
  #
  # Flow: preflight (engine and model available, as PdfManifests::Extraction does) -> prompt (Prompt) -> answer -> the
  # id forced to the given one (and a missing version or name filled from the draft) -> Profile.from_hash. An answer
  # that is not a valid profile gets ONE corrective retry quoting the error; a second failure gives up.
  #
  # Result#status: :ok (valid first time), :corrected (valid after the retry), :invalid (twice invalid),
  # :engine_unavailable, :model_missing, :failed (the client raised: timeout, CLI or API error).
  #
  #   result = PdfResults::ProfileAssist.call(pages, draft: draft.profile, id: 'go_and_swim', engine: 'devin')
  #   result.profile # => Hash or nil
  #
  class ProfileAssist
    MAX_ANSWER_QUOTE = 6000

    Result = Data.define(:profile, :status, :message, :engine, :model, :attempts, :raw, :prompt_chars, :seconds) do
      def ok? = %i[ok corrected].include?(status)
    end

    # - pages: Array of word pages (Geometry::WordSource); draft: the draft profile Hash; id: the profile id to keep;
    # - client: an LLM client (else built for +engine+); draft_trial: the ProfileTrial of the draft (computed when nil);
    # - notes: the draft notes; examples: the example profiles (default: the shipped ones); sample_pages: 1-based pages.
    def self.call(pages, draft:, id:, **options) = new(pages, draft:, id:, **options).call

    def initialize(pages, draft:, id:, client: nil, engine: nil, draft_trial: nil, notes: [], examples: nil, sample_pages: nil) # rubocop:disable Metrics/ParameterLists
      @pages = Array(pages)
      @draft = draft
      @id = id.to_s
      @client = client || PdfManifests::ClientFactory.build(engine:)
      @draft_trial = draft_trial
      @notes = notes
      @examples = examples
      @sample_pages = sample_pages
      @attempts = 0
    end

    def call
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      preflight = PdfManifests::Extraction.preflight_error(client: @client)
      return finish(nil, preflight, preflight_message(preflight), started) if preflight

      prompt = build_prompt
      @prompt_chars = prompt.size
      ask(prompt, started)
    rescue StandardError => e
      finish(nil, :failed, "#{e.class}: #{e.message}", started)
    end

    private

    def ask(prompt, started)
      profile, error = attempt(prompt)
      return finish(profile, :ok, nil, started) if profile

      profile, second_error = attempt(corrective(prompt, error))
      return finish(profile, :corrected, "first answer refused: #{error}", started) if profile

      finish(nil, :invalid, "answer refused twice: #{second_error}", started)
    end

    # [profile Hash, nil] or [nil, error message].
    def attempt(prompt)
      @attempts += 1
      answer = @client.generate(prompt:)
      @raw = answer
      hash = normalize(answer)
      return [nil, 'the answer is not a JSON object'] unless hash

      Profile.from_hash(hash)
      [hash, nil]
    rescue Profile::Invalid => e
      [nil, e.message]
    end

    # The answer with the id forced, the version and name filled when missing; nil when it is no Hash.
    def normalize(answer)
      hash = answer.is_a?(Hash) && answer.keys == ['profile'] && answer['profile'].is_a?(Hash) ? answer['profile'] : answer
      return unless hash.is_a?(Hash)

      hash = JSON.parse(hash.to_json)
      hash['id'] = @id
      hash['version'] ||= 1
      hash['name'] = @draft['name'] if hash['name'].blank?
      hash
    end

    def corrective(prompt, error)
      quoted = @raw.to_json.first(MAX_ANSWER_QUOTE)
      <<~TEXT
        #{prompt}

        Your previous answer was refused by the profile validator:
        #{error}#{placement_hint(error)}
        Previous answer (may be cut): #{quoted}
        Answer again with the corrected complete JSON object only.
      TEXT
    end

    # Where the schema has a key the validator refused at the place it was given ("'lap_labels' is not a profile key"
    # => " (the schema has it at header.lap_labels)"), or ''.
    def placement_hint(error)
      key = error.to_s[/'([^']+)' is not a/, 1]&.split('.')&.last
      places = key ? SchemaGuide.paths(Profile::Schema::TREE).map(&:first).select { |path| path.split('.').last == key } : []
      places.any? ? " (the schema has it at #{places.join(', ')})" : ''
    end

    def build_prompt
      lines_by_page = @pages.map { |words| Geometry::LineBuilder.call(Array(words)) }
      trial = @draft_trial || ProfileTrial.call(@pages, @draft)
      Prompt.new(lines_by_page:, draft: @draft, id: @id, trial:, notes: @notes, examples: @examples || ProfileRegistry.all,
                 sample_pages: @sample_pages).call
    end

    def preflight_message(error)
      hint = error == :engine_unavailable ? @client.unavailable_hint : @client.model_missing_hint
      "#{@client.engine_name}: #{error.to_s.humanize.downcase} (#{hint})"
    end

    def finish(profile, status, message, started)
      Result.new(profile:, status:, message:, engine: @client.engine_name, model: @client.model, attempts: @attempts,
                 raw: @raw, prompt_chars: @prompt_chars, seconds: (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1))
    end
  end
end
