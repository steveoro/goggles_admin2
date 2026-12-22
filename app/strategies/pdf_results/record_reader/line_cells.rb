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
    #   under ANNO on a relay row) is a marker, not a value;
    # - a run of text words no column takes that starts within or after the timing column (a DSQ reason DBMEETING prints
    #   over its points and region columns) is held as a possible note (#notes) instead: the caller takes it as the note
    #   of a record with a status, else calls #spill_notes! (spilled as above). A run with no letter never goes to a text
    #   column (it stays unused).
    #
    # - with +loose_nation+, the nation code of a line whose header has no column for it is taken out first (#nation, see
    #   LooseNation).
    #
    # Results: #cells (Cell: column = the top Band of its column, words, spilled), #laps (LapWord: word, band or nil),
    # #timing (words), #used (words), #unused (words no column takes), #leading (words no column takes, left of the first
    # text column: a lane printed where the header has no column for it), #spills (texts moved), #markers (out-of-race
    # marker words, also in #used), #notes (runs of words, not in #used), #nation (a word or nil, also in #used).
    #
    class LineCells
      include LooseNation
      include Spilling

      RUN_GAP = 0.6

      Cell = Data.define(:column, :words, :spilled) do
        def text = words.map(&:text).join(' ')
        def left = words.first.left
      end
      LapWord = Data.define(:word, :band)

      attr_reader :line, :bands, :cells, :laps, :timing, :used, :unused, :spills, :leading, :markers, :notes, :nation

      # The fields of every column of +bands+ ({ Band => [field, ...] }, stack order; [:lap] for a lap column).
      def self.fields_of(bands) = bands.bands.index_with { |band| band.lap? ? [:lap] : bands.stack(band).map(&:field) }

      # +bands+: the Geometry::ColumnBands of the line; +fields_of+: their LineCells.fields_of (cached by the caller);
      # +loose_nation+: read a nation code the header has no column for (LooseNation).
      def initialize(line, bands:, fields_of: self.class.fields_of(bands), loose_nation: false)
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
        @notes = []
        @nation = nil
        sort_words(loose_nation)
      end

      def text_cells = cells.select { |cell| text_column?(cell.column) }
      def typed_cells = cells.reject { |cell| text_column?(cell.column) }
      def cell_for(column) = cells.find { |cell| cell.column == column }
      def empty? = (cells + laps + timing).empty?

      # True when the line holds a held note, a lap, a timing, a typed value in its own column or a nation code with no
      # column (a team line, "BOLZANO NUOTO   ITA" under a no-show): it is no DSQ note (RecordBuilder#note_line?).
      def valued? = (notes + laps + timing).any? || !nation.nil? || typed_cells.any? { |cell| !cell.spilled }

      # The fields of +column+ (stack order).
      def fields(column) = @fields_of.fetch(column, [])

      # Every field of the line's header.
      def all_fields = @fields_of.values.flatten.uniq

      # Takes +words+ out of the lap timings (they stay used): a relay's first leg time in brackets (SwimmerRows).
      def drop_laps(words) = @laps.reject! { |lap| words.include?(lap.word) }
      # (0.20.47) The left edge of the column of +field+, or nil (SwimmerRows: the relay members printed left of the name).
      def left_of(field) = @fields_of.find { |_band, fields| fields.include?(field) }&.first&.left

      # The fields of each column, top label first ([[:name, :team], [:timing, :score], ...]).
      def stacks = @fields_of.values
      def text_column?(column) = FieldTypes.text?(fields(column).first)

      # Spills the runs held as #notes like any other rejected text (the record did not take them as its note).
      def spill_notes!
        held = @notes
        @notes = []
        held.each { |run| spill(run, notes: false) }
      end

      private

      def sort_words(loose_nation)
        rejected = []
        @soft = []
        assigned = Straddle.call(@bands.assign(line), self)
        assigned = take_nation(assigned) if loose_nation
        assigned.each { |band, words| rejected.concat(sort_band(band, words)) unless words.empty? }
        (@bands.unassigned(line) - [nation]).each { |word| Tokens.timing?(word.text) ? add_lap(word, nil) : rejected << word }
        spill_runs(rejected, @soft)
      end

      # Sorts the words of one band; returns the rejected ones.
      def sort_band(band, words)
        fields = fields(band)
        return ignore_words(words) if fields.first == :ignore
        return lap_words(band, words) if band.lap?
        return timing_words(band, words) if fields.first == :timing
        return text_words(band, words) if FieldTypes.text?(fields.first)

        typed_words(band, words, fields)
      end

      # The words of an ignore column are used and dropped, but those with a letter (see Spilling#spill_runs).
      def ignore_words(words)
        lettered, other = words.partition { |word| word.text.match?(/\p{L}/) }
        used.concat(other)
        @soft.concat(lettered)
        []
      end

      # A timing in a lap band, or one printed in brackets (Tokens.bracketed_timing: the FICR deltas), is a lap timing;
      # an empty pair of brackets (the delta of a row with no time) is used and dropped.
      def lap_words(band, words)
        timings, rejected = words.partition { |word| Tokens.timing?(word.text) || Tokens.bracketed_timing(word.text) }
        timings.each { |word| add_lap(word, band) }
        empty, rejected = rejected.partition { |word| word.text == '()' }
        used.concat(empty)
        rejected
      end

      # The timings and statuses of the timing column; what they reject goes to a label stacked under the timing one
      # when it takes it (the FICR "FINA" points printed under "Arrivo"), else it is rejected.
      # A status printed in two words ("Non part": GoAndSwim) is taken whole when no word of the cell is a timing.
      def timing_words(band, words)
        return @timing.concat(words) && used.concat(words) && [] if status_words?(words)

        accepted, rejected = words.partition { |word| FieldTypes.accepts?(:timing, word.text) }
        @timing.concat(accepted)
        used.concat(accepted)
        stacked = fields(band).drop(1) - [:ignore]
        rejected.empty? || stacked.empty? ? rejected : typed_words(band, rejected, stacked)
      end

      def status_words?(words)
        words.size > 1 && words.none? { |word| Tokens.timing?(word.text) } && !Tokens.status(words.map(&:text).join(' ')).nil?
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
    end
  end
end
