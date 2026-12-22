# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::FieldSheet
    #
    # The field values of one record as its cells come in, line by line (used by RecordBuilder):
    #
    # - stacked labels: the first value of a column goes to its upper label, the next one to the label below (name over
    #   team, NAZ over ANNO); a typed value goes to the first free label of its column that accepts it;
    # - a text value with no free label left is appended to the last text label of its column (wrapped names and teams,
    #   joined with one space) when +append+ is on, else it is unused;
    # - a trailing year or category code printed inside a text cell (the PDF swaps or omits the columns), a trailing
    #   nation code standing apart from the text (a gap wider than LineCells::RUN_GAP word heights, or boxes that overlap
    #   as two columns colliding do: the FIN 50 m heat sheets head "ANNO NAZ" but print "ITA 2006", the nation under the
    #   end of the name column; a last name such as "DAL ZOT" never stands apart), or the age sum printed inside the name of a relay ("Sintesi ssd 120"), is moved to
    #   its field when the header has that field, the record has no value for it and no column of the line takes it (a
    #   relay swimmer row: the fields of +relay.swimmer_rows+).
    #
    # - an out-of-race marker closing the swimmer name ("FC": FIN prints it right after the name, inside the name column,
    #   "ROSSI Mario  FC USA 1961") is a marker, not a part of the name; a team or a relay name keeps it (the label the
    #   cell fills decides, not its column: the team is stacked under the name in most layouts).
    #
    # - the nation code of a line whose header has no column for it (LineCells#nation) goes to +nation_or_category+.
    #
    # Besides the values: #unused (words no field takes) and #markers (out-of-race marker words, LineCells#markers, and
    # the one closing a swimmer name).
    #
    class FieldSheet
      PEELABLE = { year: :year, category: :nation_or_category, nation: :nation_or_category }.freeze

      attr_reader :values, :unused, :markers
      # (#restack!) The text of the first line of a stacked lower label printed over two lines or more when no value
      # tells where it starts (a no-show prints no points): the end of the name or the start of the team; else nil.
      attr_reader :unsettled

      # True when +word+ stands apart from the word before it: a gap wider than LineCells::RUN_GAP word heights, or
      # overlapping boxes (the words of one text never overlap: "AMPATZOGL." running into the "ITA" next to it).
      def self.apart?(previous, word)
        gap = word.left - previous.right
        gap.negative? || gap > LineCells::RUN_GAP * word.height
      end

      # The field the type of +word+ (the last word of a text cell, +previous+ the one before it) can be peeled into
      # (see #peel: a nation code only when it stands apart), or nil; +sums+: a relay age sum is one too.
      def self.peelable(previous, word, sums: false)
        type = FieldTypes.strong_type(word.text)
        return if type == :nation && !apart?(previous, word)

        PEELABLE[type] || (:nation_or_category if sums && FieldTypes::RELAY_SUM_RE.match?(word.text))
      end

      # +append+: continuation.text == :append; +peel+: fields a trailing word may be peeled into with no column for
      # them in the header (Profile#peel_fields); +stacked+: continuation.stacked == :by_values (#restack!).
      def initialize(append:, peel: [], stacked: false)
        @append = append
        @peel = peel
        @stacked = stacked
        @stacks = nil
        @values = {}
        @unused = []
        @markers = []
      end

      def [](field) = values[field]&.map(&:text)&.join(' ')
      delegate :key?, to: :values

      # Adds the text and typed cells of +line_cells+ (LineCells); +sums+: the anchor line of a relay (its name may end
      # with the age sum).
      # +wrap+: the text of the line continues the last text label of its column with a value (a wrapped relay name),
      # instead of filling the next free one.
      def add_line(line_cells, sums: false, wrap: false)
        @stacks ||= line_cells.stacks
        add_nation(line_cells.nation)
        line_cells.cells.each do |cell|
          next if wrap && append_wrapped(cell, line_cells)

          line_cells.text_column?(cell.column) ? add_text(cell, line_cells, sums) : add_typed(cell, line_cells)
        end
      end

      # Sets +field+ to +words+ unless it already has a value; returns the words when set, else nil.
      def set(field, words)
        return if words.empty? || key?(field)

        values[field] = words
      end

      # Moves the value of +from+ to +to+ when +to+ has none.
      def move(from, to)
        return if key?(to) || !key?(from)

        values[to] = values.delete(from)
      end

      # With +stacked+ (GoAndSwim): a text label stacked under another (the team under the name) starts on the line of
      # the value stacked at its depth in another column (the points under the time); its words printed above that line
      # continue the label above (a name wrapped over two lines, its second line above the team's). Nothing moves when
      # no such value was read or when every word of the label lies above it; with no such value and the lower label
      # over two lines or more, the text of its first line is noted as #unsettled (RecordReader::NameOrTeam settles it
      # against the teams of the document).
      def restack!
        return unless @stacked && @stacks

        @stacks.each do |stack|
          stack.each_cons(2).with_index(1) { |(upper, lower), depth| restack_pair(upper, lower, depth) }
        end
      end

      # The words of +cell+ (a text cell) left once a trailing year / category / nation code has been moved to +target+
      # (a Hash field => words: the record values by default), among the +allowed+ fields (default: those of the line's
      # header).
      def peel(cell, line_cells, target: values, allowed: nil, sums: false)
        allowed ||= line_cells.all_fields + @peel
        words = cell.words.dup
        while words.size > 1 && (field = peel_field(words, line_cells, target, sums))
          break unless allowed.include?(field)

          target[field] = [words.pop]
        end
        words
      end

      private

      def add_nation(word)
        unused << word if word && !set(:nation_or_category, [word])
      end

      def add_text(cell, line_cells, sums)
        words = peel(cell, line_cells, sums:)
        labels = line_cells.fields(cell.column).select { |field| FieldTypes.text?(field) }
        free = labels.find { |field| !key?(field) }
        words = unmarked(words) if free == :name && !sums
        return values[free] = words if free
        return unused.concat(words) unless @append && labels.any?

        values[labels.last] = values[labels.last] + words
      end

      # Appends the text +cell+ to the last text label of its column with a value (a wrapped relay name); nil when the
      # cell is no text or no label of its column has a value.
      def append_wrapped(cell, line_cells)
        return unless line_cells.text_column?(cell.column)

        filled = line_cells.fields(cell.column).reverse.find { |field| FieldTypes.text?(field) && key?(field) }
        filled && (values[filled] = values[filled] + peel(cell, line_cells))
      end

      def restack_pair(upper, lower, depth)
        return unless [upper, lower].all? { |field| FieldTypes.text?(field) && key?(field) }

        top = row_top(depth)
        return note_unsettled(lower) unless top

        above = values[lower].select { |word| word.center_y < top }
        return if above.empty? || above.size == values[lower].size

        values[upper] += above
        values[lower] -= above
      end

      def note_unsettled(field)
        lines = values[field].sort_by(&:center_y).chunk_while { |word, other| other.center_y - word.center_y < word.height / 2 }.to_a
        @unsettled = lines.first.sort_by(&:left).map(&:text).join(' ') if lines.size > 1
      end

      # The top of the value read for a typed label at +depth+ of its column (the points), or nil.
      def row_top(depth)
        field = @stacks.filter_map { |stack| stack[depth] }.find { |name| !FieldTypes.text?(name) && key?(name) }
        field && values[field].first.top
      end

      # +words+ of a swimmer name without a closing out-of-race marker, which goes to #markers.
      def unmarked(words)
        return words unless words.size > 1 && Tokens.out_of_race?(words.last.text)

        markers << words.last
        words[0...-1]
      end

      def add_typed(cell, line_cells)
        free = line_cells.fields(cell.column).find { |field| !key?(field) && FieldTypes.accepts?(field, cell.text) }
        free ? values[free] = cell.words : unused.concat(cell.words)
      end

      # The field the last of +words+ is peeled into, or nil.
      def peel_field(words, line_cells, target, sums)
        field = typed_field(words, sums)
        field unless field.nil? || target.key?(field) || taken_on_line?(words.last, line_cells)
      end

      # The field the type of the last of +words+ points to (a nation code only when it stands apart), or nil.
      def typed_field(words, sums) = self.class.peelable(words[-2], words.last, sums:)

      # True when a typed column of the line takes +word+ (its value is printed where it belongs).
      def taken_on_line?(word, line_cells)
        line_cells.typed_cells.any? { |cell| line_cells.fields(cell.column).any? { |other| FieldTypes.accepts?(other, word.text) } }
      end
    end
  end
end
