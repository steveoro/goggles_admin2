# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::LineCells
    #
    # The words of one record line sorted into cells, type-aware (used by RecordBuilder):
    #
    # - a word in a lap band is a lap timing; a word in the timing band a timing or a status; words of an +ignore+ band
    #   are used and dropped;
    # - a text band (name, team...) gives one cell; its trailing timings are lap timings with no band (FIN continuation
    #   pages print the laps without their labels, inside the team column);
    # - a typed band (year, NAZ, rank...) gives a cell when one of the labels of its column accepts the value;
    # - a word of a text column whose right edge reaches into the typed column on its right that takes its value
    #   (a right-aligned "13" under BATT) belongs to that column (Straddle);
    # - a word no band accepts (or overlapping no band) is spilled, by runs of neighbouring words: to the nearest column
    #   on its left that takes its strong type and has a label still free on the line (NAZ printed under the lap
    #   labels: a stacked label of its own column, so no :spill note), else to the nearest text column on its left, as a
    #   separate cell, with a :spill note (a team printed on the rank line of an unranked row); a timing overlapping no
    #   band is a lap timing with no band; an out-of-race marker no band takes (Tokens.out_of_race?: the "FC" FIN prints
    #   under ANNO on a relay row) is a marker, not a value.
    #
    # Results: #cells (Cell: column = the top Band of its column, words, spilled), #laps (LapWord: word, band or nil),
    # #timing (words), #used (words), #unused (words no column takes), #leading (words no column takes, left of the first
    # text column: a lane printed where the header has no column for it), #spills (texts moved), #markers (out-of-race
    # marker words, also in #used).
    #
    class LineCells
      RUN_GAP = 0.6

      Cell = Data.define(:column, :words, :spilled) do
        def text = words.map(&:text).join(' ')
        def left = words.first.left
      end
      LapWord = Data.define(:word, :band)

      attr_reader :line, :bands, :cells, :laps, :timing, :used, :unused, :spills, :leading, :markers

      # The fields of every column of +bands+ ({ Band => [field, ...] }, stack order; [:lap] for a lap column).
      def self.fields_of(bands) = bands.bands.index_with { |band| band.lap? ? [:lap] : bands.stack(band).map(&:field) }

      # +bands+: the Geometry::ColumnBands of the line; +fields_of+: their LineCells.fields_of (cached by the caller).
      def initialize(line, bands:, fields_of: self.class.fields_of(bands))
        @line = line
        @bands = bands
        @fields_of = fields_of
        @cells = []
        @laps = []
        @timing = []
        @used = []
        @unused = []
        @spills = []
        @leading = []
        @markers = []
        sort_words
      end

      def text_cells = cells.select { |cell| text_column?(cell.column) }
      def typed_cells = cells.reject { |cell| text_column?(cell.column) }
      def cell_for(column) = cells.find { |cell| cell.column == column }
      def empty? = (cells + laps + timing).empty?

      # The fields of +column+ (stack order); every field of the line's header.
      def fields(column) = @fields_of.fetch(column, [])
      def all_fields = @fields_of.values.flatten.uniq
      def text_column?(column) = FieldTypes.text?(fields(column).first)

      private

      def sort_words
        rejected = []
        Straddle.call(@bands.assign(line), self).each { |band, words| rejected.concat(sort_band(band, words)) unless words.empty? }
        @bands.unassigned(line).each { |word| Tokens.timing?(word.text) ? add_lap(word, nil) : rejected << word }
        runs(rejected.sort_by(&:left)).each { |run| spill(run) }
      end

      # Sorts the words of one band; returns the rejected ones.
      def sort_band(band, words)
        fields = fields(band)
        return used.concat(words) && [] if fields.first == :ignore
        return lap_words(band, words) if band.lap?
        return timing_words(words) if fields.first == :timing
        return text_words(band, words) if FieldTypes.text?(fields.first)

        typed_words(band, words, fields)
      end

      def lap_words(band, words)
        timings, rejected = words.partition { |word| Tokens.timing?(word.text) }
        timings.each { |word| add_lap(word, band) }
        rejected
      end

      def timing_words(words)
        accepted, rejected = words.partition { |word| FieldTypes.accepts?(:timing, word.text) }
        @timing.concat(accepted)
        used.concat(accepted)
        rejected
      end

      def text_words(band, words)
        trailing = words.reverse.take_while { |word| Tokens.timing?(word.text) }.reverse
        trailing.each { |word| add_lap(word, nil) }
        add_cell(band, words - trailing)
        []
      end

      # The whole cell when a label of the column takes it, else its first word taken by one (the rest is rejected).
      def typed_words(band, words, fields)
        takes = ->(text) { fields.any? { |field| FieldTypes.accepts?(field, text) } }
        accepted = takes.call(words.map(&:text).join(' ')) ? words : words.select { |word| takes.call(word.text) }.first(1)
        add_cell(band, accepted)
        words - accepted
      end

      def add_cell(column, words, spilled: false)
        return if words.empty?

        @cells << Cell.new(column:, words:, spilled:)
        used.concat(words)
      end

      def add_lap(word, band)
        @laps << LapWord.new(word:, band:)
        used << word
      end

      # Groups words into runs of neighbours: no band in between, no gap wider than RUN_GAP word heights.
      def runs(words)
        words.slice_when do |previous, word|
          word.left - previous.right > RUN_GAP * previous.height || @bands.bands.any? { |band| band.left >= previous.right && band.right <= word.left }
        end.to_a
      end

      # Moves +run+ to a column (see the class notes).
      def spill(run) = run.size == 1 ? spill_word(run.first) : spill_to(text_target(run.first), run)

      # A single word: an out-of-race marker, else a value for a free label of a column on its left (placed, with no
      # :spill note, when that is a stacked label of the column: the NAZ under ANNO of a 1500 m header, printed under
      # the lap labels), else a text spill.
      def spill_word(word)
        return mark(word) if Tokens.out_of_race?(word.text)

        column = typed_target(word)
        return spill_to(column || text_target(word), [word]) unless column && stacked_label?(column, word)

        add_cell(column, [word], spilled: true)
      end

      def mark(word)
        @markers << word
        used << word
      end

      # Adds +run+ to +column+ with a :spill note; with no column, to the leading words or the unused ones.
      def spill_to(column, run)
        return (leading?(run.last) ? leading : unused).concat(run) unless column

        add_cell(column, run, spilled: true)
        @spills << "#{run.map(&:text).join(' ')} -> #{column.key}"
      end

      # True when the label of +column+ taking +word+ is not its top one.
      def stacked_label?(column, word)
        fields(column).index(FieldTypes.field_for(FieldTypes.strong_type(word.text), fields(column))).to_i.positive?
      end

      # The nearest column on the left of +word+ taking its strong type and still empty on this line.
      def typed_target(word)
        type = FieldTypes.strong_type(word.text)
        return unless type && type != :timing

        columns_left_of(word).find { |column| free_label?(column) && FieldTypes.field_for(type, fields(column)) }
      end

      def text_target(word) = columns_left_of(word).find { |column| text_column?(column) }

      # True when the column has fewer cells on this line than labels (a stacked label still free).
      def free_label?(column) = cells.count { |cell| cell.column == column } < fields(column).size

      # True when +word+ lies left of the first text column.
      def leading?(word)
        first_text = @bands.bands.find { |band| text_column?(band) }
        !first_text.nil? && word.right <= first_text.left
      end

      def columns_left_of(word)
        @bands.bands.select { |band| band.left < word.left && !band.lap? }.sort_by { |band| -band.left }
      end
    end
  end
end
