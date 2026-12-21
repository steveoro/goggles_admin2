# frozen_string_literal: true

module PdfResults
  #
  # = Tokens
  #
  # Format-independent recognisers for the single strings (cells) found in Italian Master swimming
  # result PDFs. Pure functions: no state, no DB, no I/O. They let the layout profiles stay free
  # of cell-content regexps.
  #
  # Every recogniser returns +nil+ (never raises) when the text isn't what it looks for.
  #
  # == Precedence used by +type_of+
  # +:timing+ > +:year+ (4 digits, 1900..current year) > +:status+ > +:rank+ (1-2 digits, or any digits
  # followed by a degree sign / dots) > +:score+ > +:text+.
  # So a bare 2-digit number is a rank (never a 2-digit year), a bare 3-4 digit integer that is not a
  # plausible year is a score, and anything that reads as timing wins over score ("30.51").
  #
  module Tokens # rubocop:disable Metrics/ModuleLength
    module_function

    # Three parts: <min><sep><sec><sep><hun>, e.g. "4'43.38", "1:09.97", "10.22.01", "00'57\"63".
    TIMING_FULL_RE = /\A(?<min>\d{1,2})\s?['’:.]\s?(?<sec>\d{2})\s?["”.,:]\s?(?<hun>\d{1,2})\z/
    # Two parts: <sec><sep><hun>, e.g. "30.51", "42\"18", "34,18".
    TIMING_SHORT_RE = /\A(?<sec>\d{1,2})\s?["”.,]\s?(?<hun>\d{2})\z/

    # Two-digit year pivot (ported from L2Converter#adjust_2digit_year): masters up to 110 years old
    # are born in the previous century.
    MAX_AGE = 110
    FIRST_YEAR = 1900

    RANK_RE = /\A(?<rank>\d{1,3})\s?(?:°|º|\.{1,2}|\))?\z/
    SCORE_RE = /\A\(?(?<score>\d{1,4}(?:[.,]\d{1,2})?)\)?\z/
    # A score with a thousands dot and a decimal comma: "75.057,25" (DBMEETING team ranking).
    THOUSANDS_SCORE_RE = /\A\(?(?<int>\d{1,3}(?:\.\d{3})+),(?<dec>\d{1,2})\)?\z/
    # A time printed in seconds and hundredths only, any number of seconds: "74,40" (= 1'14.40).
    SECONDS_RE = /\A(?<sec>\d{1,3})[.,](?<hun>\d{2})\z/
    # A value in round brackets: "(33.43)".
    BRACKETED_RE = /\A\((?<inner>[^()]+)\)\z/
    # A leg time as a DBMEETING relay member prints it in brackets, "(00 29 24)": minutes, seconds, hundredths, spaced.
    SPACED_LAP_RE = /\A(?<min>\d{2}) (?<sec>\d{2}) (?<hun>\d{2})\z/

    # Canonical outcome codes and the strings seen in the PDFs (compared upcased, without dots, spaces
    # or trailing dashes):
    #   DSQ - disqualified:  SQ, SQU, SQUAL, Squalif (Go&Swim), DSQ, DQ, Squalificato/a/i/e, Disqualified
    #   DNS - did not start: NP, Non Partito/a/i/e (also cut short: "Non part."), ASS, Assente/i, Absent, DNS
    #   DNF - did not finish (retired): RT, RIT, Ritirato/a/i/e, Retired, DNF
    #   NC  - not classified / out of competition: NC, Non Classificato/a/i/e, FG, Fuori Gara, NT
    STATUS_MAP = {
      /\A(?:SQ|SQU|SQUAL|SQUALIF|DSQ|DQ|SQUALIFICAT[OAIE]|DISQUALIFIED)\z/ => 'DSQ',
      /\A(?:NP|NONPART(?:IT[OAIE])?|ASS|ASSENT[EI]|ABSENT|DNS)\z/ => 'DNS',
      /\A(?:RT|RIT|RITIRAT[OAIE]|RETIRED|DNF)\z/ => 'DNF',
      /\A(?:NC|NONCLASSIFICAT[OAIE]|FG|FUORIGARA|NT)\z/ => 'NC'
    }.freeze

    # Out-of-race markers (the result stands but is not ranked: "FC", fuori concorso / fuori classifica; FIN prints it
    # in the year column of a relay made of swimmers who may not compete together; "FG", fuori gara: Niagara prints it
    # in the points column), matched without dots and spaces.
    OUT_OF_RACE_RE = /\A(?:FC|FG|FUORICONCORSO|FUORICLASSIFICA|FUORIGARA)\z/
    # (0.20.51) A rank of 0 printed with its bracket: DBMEETING (Toscana regionals 2020) ranks "0)" a guest relay of
    # another region, out of the ranking and without points, its time recorded. Never a bare "0" (FICR prints lane 0).
    ZERO_RANK_RE = /\A0\)\z/

    # Record marks printed after the points of a row that set a record: RI (Italian), RR (regional), RE (European),
    # RM (world). Not an outcome: "RT" / "RIT" (retired) are statuses.
    RECORD_MARK_RE = /\A(?:RI|RR|RE|RM)\z/

    # Relay age-sum lower bound => canonical relay category code (CategoryType codes of the season).
    RELAY_CODES = {
      60 => '60-79', 80 => '80-99', 100 => '100-119', 120 => '120-159', 160 => '160-199',
      200 => '200-239', 240 => '240-279', 280 => '280-319', 320 => '320-359', 360 => '360-399'
    }.freeze

    VALID_LAP_LENGTHS = (25..5000).step(25).to_a.freeze
    GENDER_WORDS = [
      [/FEMMIN|\bDONN[EA]\b|\bFEMALE\b/, 'F'], [/MASCH|\bUOMIN[IO]\b|\bMALE\b/, 'M'], [/\bMIST[IAO]\b|\bMIXED\b|\bMX\b/, 'X']
    ].freeze
    # --------------------------------------------------------------------------------------------

    # Returns the hundredths as an Integer when the whole text is a timing; +nil+ otherwise.
    # Accepts: "4'43.38", "1:09.97", "01:34.51", "00:26.73", "10.22.01" (three dot-separated pairs
    # are always mm.ss.hh), "00'57\"63", "30.51", "42\"18", "1'08.08". Rejects seconds >= 60.
    def timing_hundredths(text)
      m = TIMING_FULL_RE.match(text.to_s.strip) || TIMING_SHORT_RE.match(text.to_s.strip)
      return unless m
      return if m[:sec].to_i >= 60

      minutes = m.names.include?('min') ? m[:min].to_i : 0
      (((minutes * 60) + m[:sec].to_i) * 100) + m[:hun].ljust(2, '0').to_i
    end

    def timing?(text)
      !timing_hundredths(text).nil?
    end

    # Hundredths of a lap value: a timing (#timing_hundredths), or a leg time printed spaced, "00 29 24" (the DBMEETING
    # relay members, kept as printed by RecordReader::InlineMembers#legs). Only for lap values (LapSolver, LapChecks,
    # Lt4Writer::Laps): three spaced numbers are never a final time. +nil+ otherwise.
    def lap_hundredths(text)
      m = SPACED_LAP_RE.match(text.to_s.strip)
      return timing_hundredths(text) unless m

      m[:sec].to_i < 60 ? ((((m[:min].to_i * 60) + m[:sec].to_i) * 100) + m[:hun].to_i) : nil
    end

    # The timing inside the brackets of "(33.43)" / "(1:00.99)" (FICR prints its lap deltas so), +nil+ for anything
    # else (a bare timing included: not timing? itself, so a bracketed time is never taken for a final time).
    def bracketed_timing(text)
      m = BRACKETED_RE.match(text.to_s.strip)
      m[:inner].strip if m && timing?(m[:inner])
    end

    # Hundredths of a time printed in seconds only ("35,21", "74,40" = 1'14.40, "116,30"): the DBMEETING lap deltas,
    # whose seconds may pass 59. +nil+ otherwise. Not a timing? by itself: alone, such a token reads as a score.
    def seconds_hundredths(text)
      m = SECONDS_RE.match(text.to_s.strip)
      m && ((m[:sec].to_i * 100) + m[:hun].to_i)
    end

    # Timing in the crawler LT4 format: "4'43.38" (minutes with apostrophe, 2-digit seconds), "34.18"
    # when under a minute. Minutes are never converted to hours ("61'02.10" stays so).
    def timing_lt4(text)
      hundredths = timing_hundredths(text)
      return unless hundredths

      minutes, rest = hundredths.divmod(6000)
      seconds, hun = rest.divmod(100)
      minutes.zero? ? format('%<s>02d.%<h>02d', s: seconds, h: hun) : format("%<m>d'%<s>02d.%<h>02d", m: minutes, s: seconds, h: hun)
    end

    # Year of birth as Integer: 4 digits within 1900..+reference_year+, or 2 digits (optionally
    # with a leading apostrophe) resolved with the L2Converter rule: age < 110 at +reference_year+
    # means 19yy, else 20yy. +reference_year+ defaults to the current year; pass the season's year.
    def year(text, reference_year: Date.current.year)
      str = text.to_s.strip
      if (m = /\A(\d{4})\z/.match(str))
        value = m[1].to_i
        value.between?(FIRST_YEAR, reference_year) ? value : nil
      elsif (m = /\A['’]?(\d{2})\z/.match(str))
        yy = m[1].to_i
        reference_year - FIRST_YEAR - yy < MAX_AGE ? FIRST_YEAR + yy : 2000 + yy
      end
    end

    # Rank as Integer ("1", "12", "3..", "1°", "1)"); nil for 0 or anything else.
    def rank(text)
      m = RANK_RE.match(text.to_s.strip)
      return unless m

      value = m[:rank].to_i
      value.positive? ? value : nil
    end

    # Canonical non-time outcome or +nil+: 'DSQ' | 'DNS' | 'DNF' | 'NC' (see STATUS_MAP).
    def status(text)
      key = text.to_s.upcase.gsub(/[.\s]/, '').sub(/-+\z/, '')
      return if key.empty?

      STATUS_MAP.each { |re, code| return code if re.match?(key) }
      nil
    end

    # True when +text+ is an out-of-race marker (see OUT_OF_RACE_RE): "FC", "F.C.", "Fuori Concorso".
    def out_of_race?(text) = OUT_OF_RACE_RE.match?(text.to_s.upcase.gsub(/[.\s]/, ''))

    # True when +text+ is the rank of a guest row, "0)" (see ZERO_RANK_RE): an out-of-race marker of the rank column.
    def zero_rank?(text) = ZERO_RANK_RE.match?(text.to_s.strip)

    # A name shorter than this is never taken for a cut name (see #same_or_cut_name?).
    CUT_NAME_MIN = 8

    # True when the swimmer names +name+ and +other+ are equal (case and spacing ignored) or one is the other cut short,
    # keeping at least CUT_NAME_MIN characters (FICR heat sheets cut the names at about 20 characters: "MONDINELLI
    # ALESSAND"; its riepilogo prints them whole).
    def same_or_cut_name?(name, other)
      name = name.to_s.squish.upcase
      other = other.to_s.squish.upcase
      return false if name.empty? || other.empty?
      return true if name == other

      shorter, longer = [name, other].sort_by(&:size)
      shorter.size >= CUT_NAME_MIN && longer.start_with?(shorter)
    end

    # True when +text+ is a record mark (see RECORD_MARK_RE), as printed: "RI", "RR", "RE", "RM" (upper case only).
    def record_mark?(text) = RECORD_MARK_RE.match?(text.to_s.strip)

    # Score (points) as Float: "814,15", "(777,52)", "909.09", "661", "75.057,25" (thousands dot, decimal comma).
    # Timings are rejected. Integers need 3-4 digits (shorter ones are ranks).
    def score(text)
      str = text.to_s.strip
      thousands = THOUSANDS_SCORE_RE.match(str)
      return "#{thousands[:int].delete('.')}.#{thousands[:dec]}".to_f if thousands

      m = SCORE_RE.match(str)
      return if m.nil? || timing?(str)

      raw = m[:score]
      return if raw.match?(/\A\d{1,2}\z/)

      raw.tr(',', '.').to_f
    end

    # Lap column label in metres: "50 m", "100m", "50", "1500 m". Only multiples of 25 up to 5000.
    def lap_label(text)
      m = /\A(\d{2,4})\s?(?:m|mt|metri)?\z/i.match(text.to_s.strip)
      return unless m

      value = m[1].to_i
      VALID_LAP_LENGTHS.include?(value) ? value : nil
    end

    # Normalised category code or +nil+. See #category_and_gender.
    def category(text, relay: false)
      category_and_gender(text, relay:)&.first
    end

    # => [code, gender] or nil, where gender is "M" | "F" | "X" (mixed) | nil when not stated.
    #
    # Individual (default): code is a CategoryType code: "M20".."M95", "U20", "U25".
    #   "M45", "M 20", "Categoria M 65" => ["M45", nil]
    #   "20M", "MASTER 20F", "MASTER 20 F" => ["M20", "M"/"F"]  (gender from the letter)
    #   "M25 Master Femmine 25 - 29", "MASTER 70 FEMMINILE" => gender from the Italian word
    #   "U20", "Under 20" => ["U20", ...]; "U25", "Under 25" => ["U25", ...]
    #   "A20", "A20 Under Maschi/Femmine/Misti" => ["M20", ...] (FICR's "A20" heading is the 20-24 group)
    #   "Master Femmine 25 - 29" (range only) => ["M25", "F"]
    # Relay (+relay: true+): code is a relay CategoryType code ("60-79", "80-99", "100-119" ... "360-399").
    #   "240-279", "Master Misti 200 - 239" => as printed, normalised ("200-239");
    #   age sums "80", "100", "120" => their range ("80-99", "100-119", "120-159"); "80X" is FIN's label of the
    #   80-99 band (the relays printed "80X" sum to 80-98; FIN never prints "80" or "60").
    def category_and_gender(text, relay: false)
      raw = text.to_s.strip
      return if raw.empty?

      str = raw.upcase
      code = relay ? relay_code(str) : individual_code(raw)
      return unless code

      gender = gender_in(str)
      gender ||= suffix_gender(raw) unless relay
      [code, gender]
    end

    # :timing | :year | :rank | :status | :score | :text (precedence in the module header).
    def type_of(text) # rubocop:disable Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
      str = text.to_s.strip
      return :timing if timing?(str)
      return :year if str.match?(/\A\d{4}\z/) && year(str)
      return :status if status(str)
      return :rank if rank(str) && (str.length <= 2 || str.match?(/\D/))
      return :score if score(str)

      :text
    end

    # --- private helpers ------------------------------------------------------------------------

    def gender_in(str)
      found = GENDER_WORDS.select { |re, _code| re.match?(str) }.map(&:last)
      found.size > 1 ? 'X' : found.first
    end

    def suffix_gender(str)
      m = /\b\d{2}\s?([MF])\b/.match(str)
      m && m[1]
    end

    def valid_age?(num)
      num.between?(20, 95) && (num % 5).zero?
    end

    # +raw+ keeps its case: a lowercase "50 m" is a lap label, never category 50 + gender M.
    def individual_code(raw) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
      up = raw.upcase
      return 'M20' if up.match?(/(?<![A-Z0-9])A\s?20\b/)

      if (m = /(?:\bU|UNDER\s?|\bA)\s?(\d{2})\b/.match(up)) && %w[20 25].include?(m[1]) && up.match?(/UNDER|\bU\d/)
        return "U#{m[1]}"
      end

      pattern = [/(?<![A-Za-z])M\s?(\d{2})\b/, /\b(\d{2})\s?[MF]\b/, /MASTER\s+(\d{2})\b/i].find do |re|
        (m = re.match(raw)) && valid_age?(m[1].to_i)
      end
      return "M#{pattern.match(raw)[1]}" if pattern

      return unless (m = /\b(\d{2})\s?-\s?(\d{2})\b/.match(raw))

      lo = m[1].to_i
      hi = m[2].to_i
      "M#{lo}" if valid_age?(lo) && (hi == lo + 4 || (lo >= 80 && hi == 99))
    end

    def relay_code(str)
      if (m = /\b(\d{2,3})\s?-\s?(\d{2,3})\b/.match(str))
        lo = m[1].to_i
        return RELAY_CODES[lo] if RELAY_CODES[lo]&.end_with?("-#{m[2].to_i}")
      end
      return RELAY_CODES[80] if str == '80X'

      m = /\A(\d{2,3})\z/.match(str)
      m ? RELAY_CODES[m[1].to_i] : nil
    end

    private_class_method :gender_in, :suffix_gender, :valid_age?, :individual_code, :relay_code
  end
end
