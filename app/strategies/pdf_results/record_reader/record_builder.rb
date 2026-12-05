# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::RecordBuilder
    #
    # Builds one Records::Result from the lines of a record (the anchor line first) under the bands in force.
    #
    # - The anchor line and the following lines go through LineCells (type-aware cells) and FieldSheet (stacked labels,
    #   wrapped text).
    # - Laps (<tt>continuation.laps: delta_row</tt>): the anchor line is a cumulative row; each following line with lap
    #   timings (or with a timing under the final time once the record has one) alternates delta row, cumulative row...
    #   The lengths come from the lap band labels (the label stacked at the row's level for the second pair of rows of a
    #   1500 m); timings with no band go to the LapSolver as unassigned.
    # - The timing band gives the final time (or a status) the first time it holds a value, then the final delta.
    # - Relays (header label +relay.when.header_has+, or a relay event): the lines below the relay row are swimmer rows
    #   (up to +relay.swimmer_rows.count+), their timings relay legs.
    # - A text-only line after a record with a status is the DSQ note (+continuation.note: dsq_reason+); so is the text
    #   printed within or after the timing column of a line with a status (LineCells#notes: DBMEETING prints the reason
    #   over its points and region columns).
    # - Packed lap tokens (+continuation.laps: { token: }+, see Profile#lap_token) are taken out of any line of the
    #   record before its cells are read: each one is a lap (Laps#packed).
    #
    class RecordBuilder
      def self.call(...) = new(...).call

      # +entries+: [line, bands] pairs, the anchor line first (a record carried over a page break has the bands of each
      # page); +context+: the Context of the record; +page+: page number of the anchor.
      def initialize(entries, profile:, context:, page:)
        @entries = entries
        @profile = profile
        @context = context
        @page = page
        @sheet = FieldSheet.new(append: profile.continuation(:text) == :append)
        @laps = Laps.new(event: context.event, page:)
        @fields_of = {}.compare_by_identity
        @swimmers = []
        @words = []
        @spills = []
      end

      def call
        @entries.each_with_index do |(line, bands), index|
          line = take_packed_laps(line)
          next unless line

          cells = LineCells.new(line, bands:, fields_of: @fields_of[bands] ||= LineCells.fields_of(bands))
          next read_note(cells) if index.positive? && note_row?(cells)

          trailing_note(cells)
          collect(cells)
          index.zero? ? read_anchor(cells) : read_continuation(cells)
        end
        Assembler.new(sheet: @sheet, context: @context, profile: @profile, relay: relay?).result(**parts)
      end

      private

      def parts
        { page: @page, laps: @laps.solve(@sheet[:timing]), swimmers: @swimmers, words: @words, spills: @spills }
      end

      def collect(cells)
        @words.concat(cells.used)
        @spills.concat(cells.spills)
        @sheet.unused.concat(cells.unused)
        @sheet.markers.concat(cells.markers)
      end

      # An unranked row prints no rank: a number in the rank column is its lane (FIN riepilogo, NON CLASSIFICATI).
      def read_anchor(cells)
        cells.leading.each { |word| read_leading(word) }
        @sheet.add_line(cells, sums: relay? == :yes)
        @sheet.move(:rank, :lane) if @context.unranked && @profile.anchor_fields.include?(:lane) && Tokens.rank(@sheet[:rank].to_s)
        @laps.cumulative_row(cells)
        read_timing(cells.timing)
      end

      # A word left of every column on the anchor line: a lane (or rank) printed where the header has no column.
      def read_leading(word)
        field = Anchor.leading_field(@profile, @context, word.text)
        return @sheet.unused << word unless field && @sheet.set(field, [word])

        @words << word
      end

      def read_continuation(cells)
        @sheet.unused.concat(cells.leading)
        return read_swimmer(cells) if swimmer_row?(cells)

        lap_row = @profile.continuation(:laps) == :delta_row && (cells.laps.any? || (cells.timing.any? && @sheet.key?(:timing)))
        delta = lap_row && @laps.next_row(cells)
        @sheet.add_line(cells)
        delta ? @sheet.unused.concat(@laps.final_delta(cells.timing)) : read_timing(cells.timing)
      end

      # The first timing-band value of the record is the final time (or a status); later ones are unused.
      def read_timing(words)
        return if words.empty?
        return @sheet.unused.concat(words) if @sheet.key?(:timing)

        @sheet.set(:timing, words.first(1))
        @sheet.unused.concat(words.drop(1))
      end

      def relay? = @relay ||= relay_header? || @context.event&.relay ? :yes : :no

      def relay_header?
        label = @profile.relay_label && Geometry::LabelMatcher.normalize(@profile.relay_label)
        label && @entries.first.last.label_bands.any? { |band| Geometry::LabelMatcher.normalize(band.key) == label }
      end

      # A relay continuation line with a name and a year, a category or a nation (a DSQ note has none of them).
      def swimmer_row?(cells)
        return false unless relay? == :yes && @swimmers.size < @profile.relay_swimmer_count && cells.text_cells.any?

        cells.typed_cells.any? || cells.text_cells.any? { |cell| cell.words.drop(1).any? { |word| FieldTypes.strong_type(word.text) && !Tokens.timing?(word.text) } }
      end

      def read_swimmer(cells)
        fields = {}
        text = cells.text_cells.flat_map { |cell| @sheet.peel(cell, cells, target: fields, allowed: @profile.relay_swimmer_fields) }
        cells.typed_cells.each { |cell| typed_swimmer_field(cell, cells, fields) }
        @swimmers << Assembler.swimmer(fields.merge(name: text).transform_values { |words| words.map(&:text).join(' ') })
        @laps.leg(cells, @swimmers.size)
        @sheet.unused.concat(cells.timing)
      end

      def typed_swimmer_field(cell, cells, fields)
        field = cells.fields(cell.column).reverse.find { |name| !fields.key?(name) && FieldTypes.accepts?(name, cell.text) }
        field ? fields[field] = cell.words : @sheet.unused.concat(cell.words)
      end

      # A line with no timing and no typed value but in a spill (a DSQ note reaching under NAZ), after a record with a
      # status (or in an unranked section), when the record has no note yet. A relay swimmer row is never a note.
      def note_row?(cells)
        return false unless @profile.continuation(:note) == :dsq_reason && @sheet[:dsq_reason].nil? && status?
        return false if cells.laps.any? || cells.timing.any? || cells.typed_cells.any? { |cell| !cell.spilled }

        !swimmer_row?(cells)
      end

      def status? = %i[timing rank].any? { |field| Tokens.status(@sheet[field]) } || @context.unranked

      # True when the cells of the line print a status in the timing or in the rank column.
      def line_status?(cells)
        cells.timing.any? { |word| Tokens.status(word.text) } ||
          cells.cells.any? { |cell| cells.fields(cell.column).first == :rank && Tokens.status(cell.text) }
      end

      # The text held by +cells+ as a note (LineCells#notes): the DSQ note of a record with a status, else spilled.
      def trailing_note(cells)
        return if cells.notes.empty?
        return cells.spill_notes! unless @profile.continuation(:note) == :dsq_reason && @sheet[:dsq_reason].nil? && (status? || line_status?(cells))

        words = cells.notes.flatten
        @sheet.set(:dsq_reason, words)
        @words.concat(words)
      end

      # Takes the packed lap tokens out of +line+ (Laps#packed); returns the line of the other words, nil when none is left.
      def take_packed_laps(line)
        matches = line.words.index_with { |word| @profile.lap_token_match(word.text) }.compact
        return line if matches.empty?

        @laps.packed(matches.values)
        @words.concat(matches.keys)
        rest = line.words - matches.keys
        Geometry::Line.new(page: line.page, words: rest) if rest.any?
      end

      def read_note(cells)
        @sheet.set(:dsq_reason, cells.line.words)
        @words.concat(cells.line.words)
      end
    end
  end
end
