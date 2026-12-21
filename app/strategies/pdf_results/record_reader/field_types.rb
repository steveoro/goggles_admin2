# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::FieldTypes
    #
    # Which printed values a profile field accepts (built on Tokens: profiles hold no cell-content regexps), and the
    # "strong" type of a token (one that can never be part of a name or a team: a timing, a 4-digit year, a category
    # code, a 3-letter nation code). A rank, timing or heat-position cell may hold a status (FICR's second layout prints
    # "NP" / "SQ" again under "Pos": Assembler keeps no heat position for it).
    #
    module FieldTypes
      TEXT_FIELDS = %i[name relay_name team].freeze
      NATION_RE = /\A[A-Z]{3}\z/
      LANE_RE = /\A\d{1,2}\z/
      HEAT_RE = /\A\d{1,3}\z/
      # A relay row may print an age sum ("100", "80X") or a sum with a gender letter ("80M") in the NAZ column.
      RELAY_SUM_RE = /\A\d{2,3}[MFX]?\z/
      CATEGORY_CODE_RE = /\A\d{2} ?[MF]\z/
      YEAR_RE = /\A(?:19|20)\d{2}\z/

      module_function

      def text?(field) = TEXT_FIELDS.include?(field)

      # True when +text+ (one cell, words joined by a space) is a value +field+ can hold.
      def accepts?(field, text)
        text = text.to_s.strip
        return false if text.empty?
        return true if text?(field) || %i[ignore badge_code].include?(field)

        TYPED.fetch(field, ->(_text) { false }).call(text)
      end

      # The field a token can only belong to (:timing, :year, :category, :nation), or nil for anything else.
      def strong_type(text)
        text = text.to_s.strip
        return :timing if Tokens.timing?(text)
        return :year if YEAR_RE.match?(text) && Tokens.year(text)
        return :category if CATEGORY_CODE_RE.match?(text) && Tokens.category(text)

        :nation if NATION_RE.match?(text)
      end

      # The field of +labels+ (an ordered list of fields) that accepts a token of strong type +type+, or nil.
      def field_for(type, labels)
        labels.find { |field| accepts?(field, SAMPLES.fetch(type)) && (type != :timing || field == :timing) }
      end

      # A rank, '-' (Niagara: a disqualified row), a status (FICR 'NP', DBMEETING 'nc') or an out-of-race marker
      # (DBMEETING 'fc': the rank column of a result outside the ranking; 0.20.51: "0)", a guest relay).
      def rank?(text)
        !Tokens.rank(text).nil? || text == '-' || !Tokens.status(text).nil? || Tokens.out_of_race?(text) || Tokens.zero_rank?(text)
      end

      def nation?(text) = NATION_RE.match?(text)
      def category?(text) = !Tokens.category(text).nil? || !Tokens.category(text, relay: true).nil? || RELAY_SUM_RE.match?(text)

      # Samples of each strong type, used to ask a field whether it takes that type.
      SAMPLES = { timing: "1'00.00", year: '1990', category: '30M', nation: 'ITA' }.freeze

      TYPED = {
        rank: ->(text) { rank?(text) },
        heat_rank: ->(text) { !Tokens.rank(text).nil? || !Tokens.status(text).nil? },
        lane: ->(text) { LANE_RE.match?(text) },
        heat: ->(text) { HEAT_RE.match?(text) },
        year: ->(text) { YEAR_RE.match?(text) || (text.match?(/\A'?\d{2}\z/) && !Tokens.year(text).nil?) },
        nation: ->(text) { nation?(text) },
        region: ->(text) { nation?(text) },
        category: ->(text) { category?(text) },
        nation_or_category: ->(text) { nation?(text) || category?(text) },
        timing: ->(text) { Tokens.timing?(text) || !Tokens.status(text).nil? },
        score: ->(text) { !Tokens.score(text).nil? || text.match?(/\A\d{1,4}(?:[.,]\d{1,2})?\z/) }
      }.freeze
    end
  end
end
