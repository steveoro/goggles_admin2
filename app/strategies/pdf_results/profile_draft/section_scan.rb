# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::SectionScan
    #
    # The section rules of the draft, from the lines that are neither header lines nor result rows:
    # - event: 'event_title' when some line reads as an event title (Titles.event);
    # - heat: a line starting with a heat word ('Serie 1 di 10', 'ACCORP.1500 Serie 5 SX'): the word as printed, then
    #   the heat (the rest of the line, its total left out);
    # - unranked: the unranked headings as printed ('NON CLASSIFICATI');
    # - category: headings repeated with at least two category codes (Tokens.category on one or two words): the words
    #   before the code as printed, the code as a +cat+ group shaped on the codes seen ('^MASTER (?<cat>\d{2}[FM])$',
    #   '^Categoria (?<cat>[MU] ?\d{2})\b'), kept only when it matches no result row and no header line.
    #
    class SectionScan
      MAX_PREFIX_WORDS = 2
      # Lines between a team ranking title and the header of its table.
      RANKING_HEADER_REACH = 4

      YEAR_OR_TIMING = %i[timing year].freeze

      Scan = Data.define(:sections, :notes, :relay_phases)
      # A category heading line: the words before the code, the code as printed, whether it ends the line, the code
      # normalised (Tokens.category), the words after it.
      Heading = Data.define(:prefix, :code, :ends, :norm, :rest)

      def initialize(lines, header_lines:)
        @lines = lines
        @headers = header_lines.to_set
        @candidates = lines.reject { |line| @headers.include?(line) || RankLines.row?(line) }
      end

      def call
        titles = @candidates.filter_map { |line| Titles.event(line.text) unless year_or_timing?(line) }
        sections = {
          'event' => titles.any? ? 'event_title' : nil, 'category' => category_rule, 'heat' => heat_rule, 'unranked' => unranked_rule
        }.compact.transform_values { |source| { 'match' => source } }
        ranking_rule&.then { |spec| sections['ranking'] = spec }
        notes = []
        notes << no_title_note if titles.empty?
        notes << 'no category heading recognised' unless sections.key?('category')
        Scan.new(sections:, notes:, relay_phases: relay_phases(titles))
      end

      private

      # Go&Swim prints its titles after a mark ('. 50 STILE LIBERO MASTER 80 FEMMINILE'), which Titles.event does not read.
      def no_title_note
        marked = @candidates.find { |line| line.text.match?(/\A[^[:alnum:]]+ /) && Titles.event(line.text.sub(/\A[^[:alnum:]]+ /, '')) }
        return 'no event title recognised' unless marked

        "no event title recognised: titles printed after a mark ('#{marked.text}') are not read by the engine"
      end

      def year_or_timing?(line) = line.words.any? { |word| YEAR_OR_TIMING.include?(Tokens.type_of(word.text)) }

      # The heat heading: the heat word as printed (first or second word: 'ACCORP.1500 Serie 5 SX'), then the heat up
      # to the end of the line ('5 SX'), the total ('di 12') left out.
      def heat_rule
        found = @candidates.filter_map { |line| heat_word(line) }
        printed = found.map(&:first).tally.max_by(&:last)&.first
        return unless printed

        prefix = found.any? { |_word, index| index.positive? } ? '(?:\\S+ )?' : ''
        "^#{prefix}#{Patterns.escape(printed)} (?<heat>.+?)(?: (?:di|of) \\d+)?$"
      end

      # [heat word as printed, its index] when one of the first two words of +line+ is a heat word followed by more.
      def heat_word(line)
        words = line.words.map(&:text)
        index = words.first(2).index { |word| Dictionary::HEAT_WORDS.include?(word.downcase) }
        [words[index], index] if index && words.size > index + 1
      end

      def unranked_rule
        printed = @candidates.map(&:text).grep(Dictionary::UNRANKED).uniq
        return if printed.empty?

        printed.size == 1 ? "^#{Patterns.escape(printed.first)}$" : "^(?:#{printed.map { |text| Patterns.escape(text) }.join('|')})$"
      end

      # The category heading regexp source, or nil. Every prefix printed before codes of one shape is kept ('» segue'
      # on a continuation page); when every heading names a gender after the code ('M25 Master Femmine 25 - 29'), the
      # +cat+ group takes the whole heading (Tokens reads the gender from it).
      def category_rule
        headings, shape = category_headings
        return if shape.nil? || headings.size < 2 || headings.map(&:norm).uniq.size < 2

        source = "^#{prefix_source(headings.map(&:prefix).uniq)}(?<cat>#{shape}#{tail_source(headings)}"
        source if Patterns.valid?(source) && safe?(Regexp.new(source))
      end

      # [headings, the shape of their codes]: every heading when the codes share one shape, else the headings of the
      # prefix printed most.
      def category_headings
        headings = @candidates.filter_map { |line| heading(line) }
        shape = Patterns.shape(headings.map(&:code))
        return [headings, shape] if shape

        headings = headings.group_by(&:prefix).values.max_by(&:size) || []
        [headings, Patterns.shape(headings.map(&:code))]
      end

      def prefix_source(prefixes)
        printed = prefixes.reject(&:empty?).map { |prefix| "#{Patterns.escape(prefix)} " }
        return printed.first.to_s if prefixes.size == 1

        "(?:#{printed.join('|')})#{'?' if prefixes.include?('')}"
      end

      # How the +cat+ group ends: the whole heading (genders printed), the end of the line, or a word boundary.
      def tail_source(headings)
        return '\\b.*)$' if headings.all? { |item| item.rest.match?(/femmin|masch|mist|donne|uomini/i) }

        headings.all?(&:ends) ? ')$' : ')\\b'
      end

      # The Heading of a category heading line (the code among its first MAX_PREFIX_WORDS + 1 words, one word tried
      # before two), or nil.
      def heading(line)
        words = line.words.map(&:text)
        return if Titles.event(line.text) || words.any? { |word| Tokens.type_of(word) == :year }

        [1, 2].each do |size|
          index = code_index(words, size)
          return heading_at(words, index, size) if index
        end
        nil
      end

      # The index of the first run of +size+ words (among the first MAX_PREFIX_WORDS + 1) read as a category code with a
      # digit, or nil.
      def code_index(words, size)
        words.first(MAX_PREFIX_WORDS + 1).each_index.find do |index|
          run = words[index, size]
          run.size == size && run.join.match?(/\d/) && Tokens.category(run.join(' '))
        end
      end

      def heading_at(words, index, size)
        code = words[index, size].join(' ')
        Heading.new(prefix: words.first(index).join(' '), code:, ends: index + size == words.size, norm: Tokens.category(code),
                    rest: words.drop(index + size).join(' '))
      end

      # True when +regexp+ matches no result row and no header line.
      def safe?(regexp)
        (@lines - @candidates).none? { |line| regexp.match?(line.text) }
      end

      # The team ranking table ({ 'match' => title regexp, 'table' => labels }) when a ranking title is printed with a
      # table header right under it (each header word as printed: rank, team, score from the Dictionary, the others
      # ignored), or nil.
      def ranking_rule
        index = @lines.index { |line| Dictionary::RANKING_TITLE.match?(line.text) }
        return unless index && Profile::Schema.const_defined?(:TABLE_FIELDS)

        title = @lines[index]
        header = @lines[(index + 1), RANKING_HEADER_REACH].find { |line| line.page == title.page && ranking_header?(line) }
        header && { 'match' => "^#{Patterns.escape(title.words.first(2).map(&:text).join(' '))}", 'table' => ranking_table(header) }
      end

      def ranking_header?(line) = line.words.any? { |word| Dictionary.label(word.text)&.first == :team } && line.words.none? { |word| Tokens.timing?(word.text) }

      def ranking_table(line)
        table_fields = Profile::Schema::TABLE_FIELDS.map(&:to_sym)
        line.words.map(&:text).uniq.to_h do |text|
          field = Dictionary.label(text)&.first
          [text, { 'field' => (table_fields.include?(field) ? field : :ignore).to_s }]
        end
      end

      # The number of legs of the relay events (from their titles: 4x50 => 4), or nil.
      def relay_phases(titles)
        titles.select { |info| info[:relay] }.map { |info| info[:length].to_i }.tally.max_by(&:last)&.first
      end
    end
  end
end
