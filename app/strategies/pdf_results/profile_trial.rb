# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileTrial
  #
  # Judges a candidate profile (a Hash, e.g. a draft, an LLM answer or the operator's edit) by running the real
  # extraction with it on the pages of a PDF: Profile.from_hash, RecordReader with the profile forced on every page,
  # Validation. Never raises: an invalid profile or a reader error gives an invalid result with the message
  # (Profile::Invalid names the key path).
  #
  # == Score (0..100, one comparable number; 0 for an invalid profile or no record)
  #   score = 100 x coverage x agreement x recall x (1 - flag share)
  # - coverage: the share of the words of the pages the profile reads (Validation report, 'coverage.overall');
  # - agreement: records / anchors, or anchors / records, whichever is <= 1 (page stats);
  # - recall: records / rank lines, at most 1: the rank lines are the lines that look like a result row whatever the
  #   profile (ProfileDraft::RankLines); 1 when the PDF has none. It catches a profile that ignores or misses rows;
  # - flag share: (the result flags of severity error + WARNING_WEIGHT x those of severity warning) per result, at
  #   most 0.5: two profiles reading the same words and rows differ by their flags (a category rule that drops the
  #   gender gives a rank_order warning per result of a mixed heading).
  #
  # Scores of the PDFs of season 262, each family profile hidden (the deterministic draft): 99.7 to 100 on the FIN,
  # FICR, DBMEETING and Niagara PDFs; 84 on the Go&Swim ones (their event titles are printed after a mark).
  #
  #   trial = PdfResults::ProfileTrial.call(pages, draft_hash)
  #   trial.valid? # => true
  #   trial.score  # => 97.3
  #   trial.to_h   # => the summary stored in the ops snapshot of the draft job (string keys)
  #
  class ProfileTrial
    PREVIEW_LIMIT = 30
    UNKNOWN_LIMIT = 10
    MAX_ERROR_SHARE = 0.5
    WARNING_WEIGHT = 0.1

    Result = Data.define(:valid, :error, :report, :pages, :detected_pages, :anchors, :records, :rank_lines, :coverage,
                         :score, :unknown_lines, :preview) do
      def valid? = valid

      # The JSON-friendly summary (string keys): what the review page shows.
      def to_h
        {
          'valid' => valid, 'error' => error, 'score' => score, 'pages' => pages, 'detected_pages' => detected_pages,
          'anchors' => anchors, 'records' => records, 'rank_lines' => rank_lines, 'coverage' => report&.dig('coverage'),
          'results' => report&.dig('results'), 'events' => report&.dig('events'), 'relays' => report&.dig('relays'),
          'flags' => report&.dig('flags'), 'errors' => report&.dig('errors'), 'warnings' => report&.dig('warnings'),
          'unknown_lines' => unknown_lines, 'preview' => preview
        }
      end
    end

    def self.call(pages, profile_hash) = new(pages, profile_hash).call

    def initialize(pages, profile_hash)
      @pages = Array(pages)
      @hash = profile_hash
      @lines = @pages.map { |words| Geometry::LineBuilder.call(Array(words)) }
    end

    def call
      profile = Profile.from_hash(@hash)
      document = RecordReader.call(@pages, profile:)
      report = Validation.call(document, profile:)
      build(profile, document, report)
    rescue Profile::Invalid => e
      invalid(e.message)
    rescue StandardError => e
      Rails.logger.warn("[PdfResults::ProfileTrial] #{e.class}: #{e.message}")
      invalid("#{e.class}: #{e.message}")
    end

    private

    def build(profile, document, report)
      stats = Array(document.pages)
      anchors = stats.sum { |stat| stat.anchors.to_i }
      records = stats.sum { |stat| stat.records.to_i }
      rank_lines = @lines.sum { |lines| ProfileDraft::RankLines.count(lines) }
      coverage = report.dig('coverage', 'overall').to_f
      Result.new(valid: true, error: nil, report:, pages: @pages.size, detected_pages: detected_pages(profile),
                 anchors:, records:, rank_lines:, coverage:, score: score(coverage:, anchors:, records:, rank_lines:, document:),
                 unknown_lines: unknown_lines(document), preview: preview(document))
    end

    # The first PREVIEW_LIMIT results read: event, rank, name (relay name), year, team, timing (or status), laps.
    def preview(document)
      pairs = Array(document.events).lazy.flat_map { |event| Array(event.results).map { |result| [event, result] } }
      pairs.first(PREVIEW_LIMIT).map { |event, result| preview_row(event, result) }
    end

    def preview_row(event, result)
      {
        'page' => result.page, 'event' => event.title.to_s.truncate(60), 'rank' => result.rank, 'name' => result.name || result.relay_name,
        'year' => result.year, 'team' => result.team, 'timing' => result.timing || result.status, 'laps' => Array(result.laps).size,
        'swimmers' => Array(result.swimmers).size
      }
    end

    # The pages on which ProfileRegistry.detect picks this profile (what PdfResults::Extraction needs to find it).
    def detected_pages(profile) = @lines.count { |lines| ProfileRegistry.detect(lines, profiles: [profile]) }

    def score(coverage:, anchors:, records:, rank_lines:, document:)
      return 0.0 if records.zero?

      agreement = [anchors, records].min.fdiv([anchors, records].max)
      recall = rank_lines.zero? ? 1.0 : [records.fdiv(rank_lines), 1.0].min
      (100 * coverage * agreement * recall * (1 - flag_share(document))).round(1)
    end

    def flag_share(document)
      results = Array(document.events).flat_map { |event| Array(event.results) }
      return 0.0 if results.empty?

      flags = results.flat_map { |result| Array(result.flags) }
      weight = flags.sum { |flag| flag.severity.to_s == 'error' ? 1.0 : WARNING_WEIGHT }
      [weight.fdiv(results.size), MAX_ERROR_SHARE].min
    end

    def unknown_lines(document)
      unknown = Array(document.flags).select { |flag| flag.code.to_s == 'unknown_line' }
      unknown.first(UNKNOWN_LIMIT).map { |flag| { 'page' => flag.page, 'text' => flag.message.to_s } }
    end

    def invalid(message)
      Result.new(valid: false, error: message.to_s.truncate(500), report: nil, pages: @pages.size, detected_pages: 0, anchors: 0,
                 records: 0, rank_lines: @lines.sum { |lines| ProfileDraft::RankLines.count(lines) }, coverage: 0.0, score: 0.0,
                 unknown_lines: [], preview: [])
    end
  end
end
