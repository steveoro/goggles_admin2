# frozen_string_literal: true

module PdfResults
  #
  # = Titles
  #
  # Pure recognisers for the title strings of a result PDF: event titles, meeting dates, pool length.
  # No DB access (the stroke tables come from PdfManifests::Lt4Builder, the date parsing from
  # Parser::SessionDate).
  #
  module Titles
    # A lone mark printed before an event title (Go&Swim: ". 50 STILE LIBERO ..."), dropped before reading it.
    LEADING_MARK_RE = /\A[.·•*] (?=\d)/

    module_function

    RELAY_RE = /(?<phases>\d)\s?x\s?(?<len>\d{2,3})/i
    INDIVIDUAL_RE = /\A\s*(?<len>\d{2,4})\s?(?:m\b|mt\b|metri\b)?(?!\d)/i
    MONTH_ALIASES = { 'may' => 'mag', 'aug' => 'ago', 'sep' => 'set', 'oct' => 'ott', 'dec' => 'dic' }.freeze
    # Numeric day ranges across two months, read before Parser::SessionDate (which takes their first numbers for a
    # day, a month and a 2-digit year): "31-08/10-11/2026" (days 31-08, months 10-11: 31 Oct to 8 Nov, the FIN Lazio
    # footer) and "31/10-08/11/2026". Groups: the last day.
    NUMERIC_RANGES = [
      %r{(?<!\d)\d{1,2}-(?<day>\d{1,2})/\d{1,2}-(?<month>\d{1,2})/(?<year>\d{4}|\d{2})(?!\d)},
      %r{(?<!\d)\d{1,2}[./]\d{1,2}\s?-\s?(?<day>\d{1,2})[./](?<month>\d{1,2})[./](?<year>\d{4}|\d{2})(?!\d)}
    ].freeze

    # Stroke words as scanned in titles: the Lt4Builder label regexp plus "Stile L." (abbreviated).
    STROKE_RE = PdfManifests::Lt4Builder::LABEL_STROKE_RE

    # Event title => { length: "400" | "4x50", stroke: "SL", gender: "F" | "M" | "X" | nil, relay: Boolean, code: "400SL" | "4X50SL" }
    # or +nil+ when the text isn't an event title (no distance, or no stroke after it).
    #
    # The code is the crawler LT4 +eventCode+ (relay: uppercase "X", mixed relays use the stroke "MI").
    # Gender comes from the words after the stroke: Femmine/Femminile/Femminili => F, Maschi/Maschile => M,
    # Misti/Mista/Mixed/"Maschi e Femmine" => X (and "Mistaffetta" => X), nil when the title doesn't say.
    # Distances must be valid ones (Lt4Builder::VALID_DISTANCES); relays are 4, 6 or 8 phases.
    def event(text)
      str = text.to_s.gsub(/\s+/, ' ').strip.sub(LEADING_MARK_RE, '')
      return if str.empty?

      length, relay, tail, mixed_prefix = split_length(str)
      return unless length

      sm = STROKE_RE.match(tail)
      stroke = sm && PdfManifests::Lt4Builder::STROKE_CODES[sm[1].upcase]
      return unless stroke

      gender = gender_in(sm.post_match)
      gender ||= 'X' if mixed_prefix
      { length:, stroke:, gender:, relay:, code: "#{length.upcase}#{stroke}" }
    end

    # Date text => "YYYY-MM-DD" or nil. Handles "Verolanuova, 25/10/2026", "FIRENZE --- 8 Novembre 2026",
    # "01/11/2026", "24 ott 2026"; a range gives its last day ("24-25 Ott 2026", as Parser::SessionDate.from_eu_text
    # does; "31-08/10-11/2026" and "31/10-08/11/2026": 2026-11-08, see NUMERIC_RANGES).
    def meeting_date(text)
      parts = numeric_range_end(text) || Parser::SessionDate.from_eu_text(text)
      return unless parts

      day, month, year = parts
      year = year.to_i
      year += 2000 if year < 100
      month = month_number(month)
      return unless month && Date.valid_date?(year, month, day.to_i)

      format('%<y>04d-%<m>02d-%<d>02d', y: year, m: month, d: day.to_i)
    end

    # "V. 50m", "Vasca 25 m", "vasca da 25", "8 corsie 25m" => "25" | "50"; nil otherwise.
    def pool_length(text)
      str = text.to_s
      m = /\bV\.\s?(25|50)\s?m?\b/i.match(str) ||
          /\bvasca\s+(?:da\s+|di\s+)?(25|50)\b/i.match(str) ||
          /\bcorsie\s+(25|50)\s?m\b/i.match(str) ||
          /\b(25|50)\s?m\s+(?:pool|vasca)\b/i.match(str)
      m && m[1]
    end

    # => [length, relay, text after the length, "Mistaffetta" prefix?] or nil
    def split_length(str)
      m = RELAY_RE.match(str)
      if m && [4, 6, 8].include?(m[:phases].to_i) && [50, 100, 200].include?(m[:len].to_i)
        return ["#{m[:phases]}x#{m[:len]}", true, m.post_match, m.pre_match.match?(/mistaffetta/i)]
      end

      m = INDIVIDUAL_RE.match(str)
      return unless m && PdfManifests::Lt4Builder::VALID_DISTANCES.include?(m[:len].to_i)

      [m[:len].to_i.to_s, false, m.post_match, false]
    end

    def gender_in(str)
      fem = str.match?(/(?i:femmin|\bdonn[ae]\b)|\bF\b/)
      mal = str.match?(/(?i:masch|\buomin[ie]\b)|\bM\b/)
      return 'X' if (fem && mal) || str.match?(/\bmist[iao]\b|\bmixed\b|\bmx\b/i)

      return 'F' if fem

      mal ? 'M' : nil
    end

    # [day, month, year] of the last day of a NUMERIC_RANGES range in +text+, or nil.
    def numeric_range_end(text)
      found = NUMERIC_RANGES.lazy.filter_map { |regexp| regexp.match(text.to_s) }.first
      found && [found[:day], found[:month], found[:year]]
    end

    def month_number(month)
      return month.to_i if month.to_s.match?(/\A\d+\z/) && month.to_i.between?(1, 12)

      key = month.to_s.downcase[0..2]
      key = MONTH_ALIASES.fetch(key, key)
      idx = Parser::SessionDate::MONTH_NAMES.index(key)
      idx && (idx + 1)
    end

    private_class_method :split_length, :gender_in, :numeric_range_end, :month_number
  end
end
