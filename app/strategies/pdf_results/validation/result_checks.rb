# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::ResultChecks
    #
    # The checks of one Records::Result: 'ungrounded', 'lap_sum', 'lap_order', 'year', 'no_timing' and
    # 'relay_swimmers' (see PdfResults::Validation). Flags are appended to Result#flags.
    #
    class ResultChecks
      Values = Lt4Writer::Values
      GROUNDED_FIELDS = %i[rank name relay_name team year nation timing score lane badge_code dsq_reason].freeze
      # A number printed inside a word: a lap value may be one (a packed lap token, '-50m00.35.21(35,21)').
      NUMBER_RE = /\d[\d.,:'"’”]*\d|\d/

      # - reference_year: the FIN age reference year of the meeting (see Validation#reference_year);
      # - inline_members: true when the profile prints the relay members on one line (a relay reading none is an error).
      def initialize(reference_year:, inline_members: false)
        @reference_year = reference_year
        @inline_members = inline_members
      end

      # +info+: Lt4Writer::Values.event_info of the event (nil when its code is unknown: no lap or relay check).
      def call(result, info)
        @result = result
        ungrounded
        LapChecks.new(result, info, method(:add)).call if info
        years
        no_timing
        relay_swimmers(info[:phases]) if info&.dig(:relay)
      end

      private

      def add(code, severity, message)
        Validation.flag!(@result, code, message, page: @result.page, severity:)
      end

      def ungrounded
        words = Array(@result.words)
        return if words.empty?

        texts = words.to_set { |word| grounding_form(word.text) }
        lap_texts = texts | words.flat_map { |word| word.text.scan(NUMBER_RE) }
        printed_values.each do |label, value|
          missing = missing_tokens(value, label.start_with?('lap ') ? lap_texts : texts)
          add('ungrounded', :error, "#{label} '#{value}' is not on the page (#{missing.join(' ')})") if missing.any?
        end
      end

      # The tokens of +value+ (grounding forms) not in +known+.
      def missing_tokens(value, known)
        value.to_s.split.map { |token| grounding_form(token) }.reject { |token| token.empty? || known.include?(token) }
      end

      # [[label, printed value], ...] of the values a reader takes from the record's own words.
      def printed_values
        values = GROUNDED_FIELDS.map { |field| [field.to_s.tr('_', ' '), @result[field]] }
        Values.sorted_laps(@result).each do |length, lap|
          values << ["lap #{length}m", lap.timing] << ["lap #{length}m delta", lap.delta]
        end
        Array(@result.swimmers).each.with_index(1) do |member, idx|
          values << ["member #{idx} name", member.name] << ["member #{idx} year", member.year] << ["member #{idx} nation", member.nation]
        end
        values.reject { |_label, value| value.to_s.strip.empty? }
      end

      # Text compared by the grounding check: leading and trailing punctuation dropped on both sides.
      def grounding_form(text)
        text.to_s.strip.gsub(/\A[[:punct:]]+|[[:punct:]]+\z/, '')
      end

      def years
        printed = [['year', @result.year]]
        Array(@result.swimmers).each.with_index(1) { |member, idx| printed << ["member #{idx} year", member.year] }
        printed.each do |label, text|
          next if text.to_s.strip.empty?

          message = year_problem(text)
          add('year', :warn, "#{label} #{message}") if message
        end
        missing_member_years
      end

      # A warning when some relay members print a year and others none: a swimmer to match without a year, and, where the
      # years are read in print order (GoAndSwim prints them in a column of their own), years that may be shifted.
      # (0.20.45) One warning per relay: in print order the member left without a year is not surely the one whose year
      # is missing.
      def missing_member_years
        members = Array(@result.swimmers)
        blank = members.each_index.select { |idx| members[idx].year.to_s.strip.empty? }
        return if blank.empty? || blank.size == members.size

        printed = members.size - blank.size
        who = blank.one? ? "member #{blank.first + 1} has" : "members #{blank.map { |idx| idx + 1 }.join(', ')} have"
        others = blank.one? ? "the missing one may be another member's" : "the missing ones may be other members'"
        add('year', :warn, "#{who} no year, #{printed} of #{members.size} do (where the years are read in print order, #{others})")
      end

      def year_problem(text)
        year = Tokens.year(text.to_s, reference_year: @reference_year)
        return "'#{text}' is not a year of birth" unless year

        first = @reference_year - MAX_AGE
        last = @reference_year - MIN_AGE
        "#{year} is implausible for a Master swimmer (#{first}..#{last})" unless year.between?(first, last)
      end

      def no_timing
        return if Tokens.timing?(@result.timing) || Values.status(@result)

        add('no_timing', :error, "neither a timing nor a status (timing '#{@result.timing}')")
      end

      def relay_swimmers(expected)
        count = Array(@result.swimmers).count { |member| Values.text(member.name) }
        return if count == expected

        add('relay_swimmers', count.zero? && !@inline_members ? :warn : :error, "#{count} relay member(s) instead of #{expected}")
      end
    end
  end
end
