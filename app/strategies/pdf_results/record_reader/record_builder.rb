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
    #   1500 m); timings with no band go to the LapSolver as unassigned. A continuation line without a letter is read
    #   under the bands of the lap row of its level when the header prints one (Geometry::ColumnBands#lap_row: the
    #   Niagara 800 and 1500 m, whose later lap labels start under the year or the name).
    # - The timing band gives the final time (or a status) the first time it holds a value, then the final delta.
    # - A time printed under the lap label of the event's full distance is the final time when the timing column prints
    #   none (FICR: a disqualified row keeps its time in the last lap column, the crawlers keep it as the result time),
    #   never on a row that did not start (0.20.54: FICR prints on an "NP" row the lap times of another lane of its
    #   heat: Assembler.marked_no_show?; Assembler#result drops its laps too).
    # - Relays (header label +relay.when.header_has+, or a relay event): the lines below the relay row are swimmer rows
    #   (up to +relay.swimmer_rows.count+, see SwimmerRows), their timings relay legs. With +relay.swimmer_rows.marker+
    #   the text of a line below the relay row carrying the first swimmer year continues the relay name (GoAndSwim
    #   prints a long relay name over two lines, the years starting on the second one). With
    #   +relay.swimmer_rows.separator+ a line starting left of the name column is member text, read whole before
    #   anything else (DBMEETING, SwimmerRows#inline?).
    # - A text-only line after a record with a status is the DSQ note (+continuation.note: dsq_reason+), unless it starts
    #   where the text above it in the same column starts (a wrapped team: FICR "MANTOVA NUOTO" / "MASTER ASD" under an
    #   NP row; a FIN note is indented), and so is the text-only line right below such a note line (a note printed
    #   over two lines: GoAndSwim "- Cambio anticipato del terzo" / "frazionista"); so is the text printed within or
    #   after the timing column of a line with a status (LineCells#notes: DBMEETING prints the reason over its points
    #   and region columns, FICR on the line of a wrapped team): the rest of such a line is read as usual. A line holding
    #   nothing but such text right below the line that gave the note goes on with it (0.20.57: FICR "Arrivo Irregolare" /
    #   "Frazione Rana").
    # - Packed lap tokens (+continuation.laps: { token: }+, see Profile#lap_token) are taken out of any line of the
    #   record before its cells are read: each one is a lap (Laps#packed).
    #
    class RecordBuilder
      include Notes

      def self.call(...) = new(...).call

      # +entries+: [line, bands] pairs, the anchor line first (a record carried over a page break has the bands of each
      # page); +context+: the Context of the record; +page+: page number of the anchor.
      def initialize(entries, profile:, context:, page:)
        @entries = entries
        @profile = profile
        @context = context
        @page = page
        @sheet = FieldSheet.new(append: profile.continuation(:text) == :append, peel: profile.peel_fields,
                                stacked: profile.continuation(:stacked) == :by_values)
        @laps = Laps.new(event: context.event, page:, even: profile.lap_spacing == :even, rows: !profile.relay_swimmer_marker.nil?)
        @fields_of = {}.compare_by_identity
        @swimmers = SwimmerRows.new(profile:, unused: @sheet.unused, relay: relay? == :yes, legs: context.event&.length.to_s[/\A(\d+)x/i, 1]&.to_i,
                                    relay_name: -> { @sheet[:name] })
        @text_lefts = {}
        @words = []
        @spills = []
      end

      def call
        @entries.each_with_index do |(line, bands), index|
          line = take_packed_laps(line)
          next unless line

          bands = lap_row_bands(line, bands)
          read_line(LineCells.new(line, bands:, fields_of: @fields_of[bands] ||= LineCells.fields_of(bands), loose_nation: @profile.loose_nation?), index)
        end
        @sheet.set(:timing, [@laps.full_distance_word]) if @laps.full_distance_word && !Assembler.marked_no_show?(@sheet, @profile)
        @sheet.restack! # (continuation.stacked: a name wrapped above the team)
        Assembler.new(sheet: @sheet, context: @context, profile: @profile, relay: relay?).result(**parts)
      end

      private

      # Line +index+ of the record: the member text of a relay (separator mode, read whole), a note line, or its cells
      # read as usual.
      def read_line(cells, index)
        return @words.concat(@swimmers.read_inline(cells)) if index.positive? && @swimmers.inline?(cells)
        return read_note(cells, index) if note_line?(cells, index)

        trailing_note(cells, index)
        collect(cells)
        index.zero? ? read_anchor(cells) : read_continuation(cells)
      end

      # (the words the profile drops count as read: Profile#dropped_word?)
      def parts
        words = @words + @profile.dropped_words(@sheet.unused)
        { page: @page, laps: @laps.solve(@sheet[:timing], legs: @swimmers.inline_legs), swimmers: @swimmers.to_a, words:, spills: @spills }
      end

      def collect(cells)
        cells.text_cells.each { |cell| @text_lefts[cell.column] = cell.left unless cell.spilled } unless @swimmers.marked_line?(cells)
        @words.concat(cells.used)
        @spills.concat(cells.spills)
        @sheet.unused.concat(cells.unused)
        @sheet.markers.concat(cells.markers)
      end

      # The bands of the lap row of the next lap level for a line without a letter (lap timings, the final time, the
      # points), when the header prints that level as a lap row (never level 0: the anchor line); else +bands+.
      def lap_row_bands(line, bands) = (bands.lap_row(@laps.next_level) unless line.text.match?(/[[:alpha:]]/)) || bands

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
        return read_swimmer(cells) if @swimmers.row?(cells) || @swimmers.continued?(cells)
        return @swimmers.complete(cells) if @swimmers.tail?(cells)

        delta = lap_row?(cells) && @laps.next_row(cells)
        @sheet.add_line(cells, wrap: @swimmers.take_values!(cells).any?) # (a wrapped relay name carries the first year)
        delta ? @sheet.unused.concat(@laps.final_delta(cells.timing)) : read_timing(cells.timing)
      end

      def lap_row?(cells) = @profile.continuation(:laps) == :delta_row && (cells.laps.any? || (cells.timing.any? && @sheet.key?(:timing)))

      # The first timing-band value of the record is the final time (or a status); later ones are unused.
      # The first word of the timing column is the timing (or its status); a status printed in two words ("Non part",
      # LineCells#timing_words) is taken whole.
      def read_timing(words)
        return if words.empty?
        return @sheet.unused.concat(words) if @sheet.key?(:timing)

        taken = words.size > 1 && Tokens.status(words.map(&:text).join(' ')) && Tokens.status(words.first.text).nil? ? words : words.first(1)
        @sheet.set(:timing, taken)
        @sheet.unused.concat(words - taken)
      end

      def relay? = @relay ||= @profile.relay_header?(@entries.first.last) || @context.event&.relay ? :yes : :no

      # A swimmer row, or a line continuing a marked one (SwimmerRows#continued?): its laps are a relay leg, or the next
      # lap row of the record when the rows are marked (Laps +rows+).
      def read_swimmer(cells)
        @swimmers.row?(cells) ? @swimmers.read(cells, @sheet) : @swimmers.add(cells)
        @sheet.unused.concat(@laps.leg(cells, @swimmers.size))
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
    end
  end
end
