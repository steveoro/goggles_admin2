# frozen_string_literal: true

module Import
  #
  # = Import::RelayCategory
  #
  # The one rule for the category of a relay result: a relay CategoryType code of the season (a band of the
  # members' age sum, such as "120-159", or the season's undivided "absolute" one, "000-999"). Used by Phase 5
  # (Phase5::DataIntegrator, which stages each relay under the resolved code), by the computed relay categories of
  # the PDF extraction (through Import::CategoryComputer.compute_relay_category) and, for the code -> category step
  # only (.code_for), by Phase 6 (Import::Committers::RelayPrograms) and its preflight.
  #
  # Rules of .resolve:
  # 1. a printed category of the season wins (source 'printed'), even when the members' age sum gives another band:
  #    the mismatch is recorded (consistent: false), never corrected (the result PDF is the source of truth). The
  #    printed shorthands are read as well: "M120", "120", "80X" (FIN's label of the 80-99 band), "120 - 159";
  # 2. the season's undivided category only when the source says so (source 'undivided'): its code ("000-999") or
  #    an "absolute" token (UNDIVIDED_TOKENS: Go&Swim writes 'A' for the relays ranked "assoluti");
  # 3. nothing printed (or nothing valid) and a year of birth for every member: the band of the age sum (source
  #    'computed'), a real code of the season (never a non-DB code like "X171");
  # 4. anything else is 'unresolved' (code nil): Phase 5 does not stage the relay and its verdict asks for a review (the
  #    commit leaves it out only when the operator confirms it).
  #
  # The members' ages are taken at .age_reference_year (AGE_REFERENCE).
  #
  # @author Steve A.
  #
  module RelayCategory
    # The year the members' ages are taken at: :meeting_year (the calendar year of the race) or :season_end_year
    # (the reference of the FIN individual categories, see Import::CategoryComputer.individual_age).
    # Measured on the FIN result PDFs of seasons 252 and 262 (2064 relays printing a category and four years of
    # birth, crawler/data/pdfs/<season>): the meeting year fits 99.1% of them, in autumn (288/293; season end year
    # 257/293) as in spring (1758/1771; season start year 1447/1771). To re-check on new PDFs: pdftotext -layout each
    # FIN result PDF, take every relay row (printed band) with its four member years, count the rows whose band
    # covers the sum at each candidate year.
    AGE_REFERENCE = :meeting_year

    # Printed texts meaning "the relays of this event are not divided by age" (the season's undivided category).
    UNDIVIDED_TOKENS = %w[A ASS ASSOLUTI ASSOLUTO ABSOLUTE].freeze

    # Members of a relay when the event does not say how many legs it has ("4x50" => 4).
    DEFAULT_LEGS = 4

    SOURCES = %w[printed computed undivided unresolved].freeze

    #
    # = Resolution
    #
    # - code: the relay category code of the season, or nil (unresolved);
    # - source: 'printed' | 'computed' | 'undivided' | 'unresolved';
    # - age_sum: the members' age sum, nil unless every member has a year of birth;
    # - consistent: for a printed band, whether it covers the age sum (true / false); nil when it can't be checked
    #   (no age sum, undivided, computed or unresolved);
    # - computed_code: the band the age sum gives (for the review), nil without an age sum or a band covering it;
    # - printed: the source text of the category (stripped; nil when blank).
    #
    Resolution = Data.define(:code, :source, :age_sum, :consistent, :computed_code, :printed) do
      def resolved? = code.present?
      def inconsistent? = consistent == false
    end

    module_function

    # Resolves the category of a relay result (see the module comment).
    #
    # == Params:
    # - source_category: the printed category text (or code) of the source row, nil when none;
    # - years_of_birth: one entry per member listed by the source (Integer year, nil when unknown);
    # - meeting_date: Date or "YYYY-MM-DD" (the age reference, see .age_reference_year);
    # - categories_cache: the PdfResults::CategoriesCache of the season (nil: a printed code can't be checked and
    #   nothing can be computed; its #season serves AGE_REFERENCE :season_end_year);
    # - legs: the members of a complete relay (the event's "4x50" => 4, see .legs_of; default DEFAULT_LEGS).
    #
    # == Returns:
    # a Resolution.
    def resolve(source_category:, years_of_birth:, meeting_date:, categories_cache:, legs: nil)
      season = categories_cache.season if categories_cache.respond_to?(:season)
      printed = source_category.to_s.strip.presence
      age_sum = age_sum(years_of_birth, meeting_date:, season:, legs:)
      computed_code, = computed_category(age_sum, categories_cache)
      code, undivided = code_for(printed, categories_cache)
      facts = { age_sum:, computed_code:, printed: }

      return Resolution.new(code:, source: 'undivided', consistent: nil, **facts) if undivided
      return Resolution.new(code:, source: 'printed', consistent: band_covers(categories_cache, code, age_sum), **facts) if code
      return Resolution.new(code: computed_code, source: 'computed', consistent: nil, **facts) if computed_code

      Resolution.new(code: nil, source: 'unresolved', consistent: nil, **facts)
    end

    # [code, undivided] of a printed relay category: the relay category code of the season it names, and true when
    # that is the undivided one; nil when the text names none. Reads exact codes ("120-159", "000-999"), ranges with
    # spaces ("120 - 159"), the shorthands "M120", "120", "80X" (the band covering the number) and UNDIVIDED_TOKENS.
    # Without a categories cache nothing can be checked: a printed text is kept as it is (never undivided).
    def code_for(printed, categories_cache)
      text = printed.to_s.strip.upcase
      return if text.empty?
      return [text, false] if categories_cache.nil?

      code = exact_code(text, categories_cache) || token_code(text, categories_cache) || shorthand_code(text, categories_cache)
      code && [code, categories_cache[code].undivided?]
    end

    # The members' age sum, nil unless the relay is complete: +legs+ members (default DEFAULT_LEGS), each one with a
    # plausible year of birth. Ages at .age_reference_year.
    def age_sum(years_of_birth, meeting_date:, season: nil, legs: nil)
      years = Array(years_of_birth)
      reference = age_reference_year(meeting_date:, season:)
      return unless reference && years.size == (legs || DEFAULT_LEGS)
      return unless years.all? { |year| year.to_i.between?(1900, reference) }

      years.sum { |year| reference - year.to_i }
    end

    # [code, category type] of the band covering +age_sum+ (never the undivided category); nil when there's none
    # (or no age sum, or no cache).
    def computed_category(age_sum, categories_cache)
      return unless age_sum && categories_cache

      categories_cache.find_category_for_age(age_sum, relay: true)
    end

    # The year the members' ages are taken at (AGE_REFERENCE): the meeting's year, or the season's end year.
    # nil when +meeting_date+ can't be read.
    def age_reference_year(meeting_date:, season: nil)
      return season.end_date.year if AGE_REFERENCE == :season_end_year && season&.end_date

      Date.parse(meeting_date.to_s).year
    rescue ArgumentError, TypeError
      nil
    end

    # Members of a complete relay of +event+ (an LT4 event: "4X50SL" / eventLength "4x50" => 4), default DEFAULT_LEGS.
    def legs_of(event)
      text = [event['eventLength'], event['eventCode'], event['distance']].compact.join(' ')
      legs = text[/(\d+)\s*X/i, 1].to_i
      legs.positive? ? legs : DEFAULT_LEGS
    end

    # For the review: true / false when the printed band +code+ covers / misses +age_sum+; nil without an age sum.
    def band_covers(categories_cache, code, age_sum)
      category = categories_cache[code] if age_sum && categories_cache
      return unless category

      (category.age_begin..category.age_end).cover?(age_sum)
    end

    def exact_code(text, categories_cache)
      code = text.gsub(/\s*-\s*/, '-')
      code if relay_code?(categories_cache, code)
    end

    def token_code(text, categories_cache)
      return unless UNDIVIDED_TOKENS.include?(text)

      categories_cache.find_undivided_category(relay: true)
    end

    # "M120" / "M 80" / "120" / "80X": the band covering the number (an age sum or the start of a band).
    def shorthand_code(text, categories_cache)
      number = text[/\AM?\s?(\d{2,3})X?\z/, 1]
      return unless number

      categories_cache.find_category_for_age(number.to_i, relay: true)&.first
    end

    def relay_code?(categories_cache, code)
      category = categories_cache[code]
      category.present? && category.relay?
    end

    private_class_method :band_covers, :exact_code, :token_code, :shorthand_code, :relay_code?
  end
end
