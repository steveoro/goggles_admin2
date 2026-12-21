# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Validation
  #
  # Checks a PdfResults::Records::Document (as produced by the record reader) and returns a report. Each check adds
  # Records::Flag rows with a stable +code+ (a String) and a readable +message+: to the Result it concerns
  # (Result#flags) or, for the page checks, to Document#flags (with the page number). A flag equal to one already
  # present is not added again, so a second run on the same document changes nothing; the reader's own flags are
  # never removed (its per-page :no_profile flag stands for this check's). The LT4 writer turns every flag into a
  # '_meta.warnings' line: run the validation first.
  #
  # == Checks (code, severity)
  # - 'ungrounded' (error): a printed value of a result (rank, name, relay name, team, year, nation, timing, score,
  #   lane, badge, DSQ reason, lap timings, relay members) with a token missing from the texts of Result#words
  #   (skipped when the result has no words; a lap value may also be a number printed inside a word, as in the packed
  #   lap token '-50m00.35.21(35,21)'): the reader produced something the page does not hold;
  # - 'lap_sum' (warn): a cumulative minus the previous one differs from the printed delta, the cumulative at the
  #   final distance differs from the final time, or the deltas of a complete lap list do not add up to it
  #   (0 hundredths of tolerance; only where both sides are printed and readable);
  # - 'lap_order' (warn): cumulative times not increasing (the final time counts as the last one);
  # - 'rank_order' (warn): within the scope of the printed ranks (Validation::RankScope: category + gender, heat, or
  #   the whole event), a better rank with a slower time (ties allowed);
  # - 'year' (warn): unreadable year of birth, or an age outside MIN_AGE..MAX_AGE in the reference year: the youngest
  #   season category (U20) starts at 16, the oldest ones (M95, then 'MA0' from 100) hardly see anyone past 105; the
  #   reference year is the FIN one (the season's second calendar year for a meeting from September on, as
  #   GogglesDb::Swimmer#age_for_category_range);
  # - 'no_timing' (error): neither a timing nor a status (DSQ, DNS, DNF, NC);
  # - 'relay_swimmers' (error; warn when none is printed, but with a separator profile, 0.20.50): a relay with a number of
  #   named members other than the phases of its event (4x, 6x, 8x);
  # - 'anchors_vs_records' (error): a page whose rank anchors differ from its records;
  # - 'coverage' (warn under COVERAGE_WARN, error under COVERAGE_ERROR): assigned words / words of a page;
  # - 'no_profile': a page with words and no profile (warn); no profile on any page (error);
  # - 'duplicate_swim' (error): one swim read twice in an individual event (same time, same or cut name; see
  #   Validation::DuplicateSwims).
  #
  # == Report (string keys, JSON-friendly: it is stored in an ops snapshot)
  #   { 'pages', 'events', 'results', 'relays', 'relay_swimmers', 'rank_scopes' => { 'category' | 'heat' | 'event' => n },
  #     'coverage' => { 'overall' => Float | nil, 'worst_page' => { 'page', 'ratio' } | nil },
  #     'flags' => { code => count }, 'errors', 'warnings', 'ok' => Boolean,
  #     'flagged' => [{ 'page', 'event', 'name', 'code', 'severity', 'message' }, ...] (first FLAGGED_LIMIT, errors first) }
  # The counts cover every flag of the document, the reader's own included.
  #
  class Validation
    CODES = %w[ungrounded lap_sum lap_order rank_order year no_timing relay_swimmers anchors_vs_records coverage
               no_profile duplicate_swim].freeze
    COVERAGE_WARN = 0.98
    COVERAGE_ERROR = 0.90
    MIN_AGE = 16
    MAX_AGE = 105
    FLAGGED_LIMIT = 50

    # +meeting_date+ ("YYYY-MM-DD", optional): the age reference when the document prints no readable date (the
    # crawled link data or the PDF file name, see PdfResults::Extraction). +profile+ (0.20.52, optional): the Profile
    # the document was read with (a profile trial's candidate), else the registry profile of its +profile_id+.
    def self.call(document, meeting_date: nil, profile: nil)
      new(document, meeting_date:, profile:).call
    end

    # Appends to +record+ (a Records::Result or Records::Document) a Records::Flag with a String code, unless an equal
    # flag is already there.
    def self.flag!(record, code, message, page:, severity:)
      flag = Records::Flag.new(code: code.to_s, message:, page:, severity:)
      record.flags = Array(record.flags)
      record.flags << flag unless record.flags.include?(flag)
    end

    def initialize(document, meeting_date: nil, profile: nil)
      @document = document
      @fallback_date = meeting_date
      @profile = profile
    end

    # (0.20.50) True when the document's profile prints the relay members on one line (+relay.swimmer_rows.separator+).
    def inline_members?
      profile = @profile || (ProfileRegistry.find(@document.profile_id) if @document.profile_id.present?)
      profile&.relay_swimmer_separator.present?
    end

    def call
      PageChecks.new(@document).call
      checks = ResultChecks.new(reference_year:, inline_members: inline_members?)
      Array(@document.events).each do |event|
        info = Lt4Writer::Values.event_info(event)
        Array(event.results).each { |result| checks.call(result, info) }
      end
      RankOrder.new(@document).call
      DuplicateSwims.new(@document).call
      Report.new(@document).to_h
    end

    private

    # The FIN age reference year: the meeting's (or today's) year, plus one from September on.
    def reference_year
      date = meeting_date || Date.current
      date.month > 8 ? date.year + 1 : date.year
    end

    def meeting_date
      text = Lt4Writer::Values.text(@document.meeting&.date)
      iso = text&.match?(/\A\d{4}-\d{2}-\d{2}/) ? text[0, 10] : Titles.meeting_date(text.to_s)
      iso ||= @fallback_date.to_s[/\A\d{4}-\d{2}-\d{2}/]
      iso && Date.parse(iso)
    rescue Date::Error
      nil
    end
  end
end
