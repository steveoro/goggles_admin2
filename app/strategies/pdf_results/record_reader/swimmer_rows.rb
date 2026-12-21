# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::SwimmerRows
    #
    # The swimmer rows of a relay record (used by RecordBuilder), up to +relay.swimmer_rows.count+:
    #
    # - a swimmer row is a continuation line with a name and a value of a swimmer field (+relay.swimmer_rows.fields+
    #   but the name: a year, a category or a nation) in a column of that field, or printed at the end of the name
    #   (peeled as FieldSheet does it: a nation code only when it stands apart, so "FRANCIACORTA ASD", the end of a
    #   wrapped team, is no swimmer; only the last word, so the team line "FITNESS CENTER 2021 SSD" under a FICR relay
    #   row is none either); a DSQ note, a wrapped team or the delta row of the relay (the points under the final time)
    #   have none; also a line of text only starting where the name of the last swimmer row starts, while the relay
    #   lacks swimmers: a swimmer printed without year nor category (9° Trofeo Flegreo 2024, p. 84: read into the relay
    #   name before, the relay with three swimmers);
    # - a tail line holds no text, only values of swimmer fields the last swimmer row lacks: it completes that row (FICR
    #   prints the year of each relay swimmer on the line below the name);
    # - the values go to the fields of the swimmer by column (the lower label first: NAZ over ANNO); what fits no free
    #   field is unused.
    #
    # With +relay.swimmer_rows.marker+ (GoAndSwim: "~ NAME", the years in a column of their own, one per line from the
    # first swimmer on, while the first name wraps with its leg time in brackets, "( 00'28"12 )"):
    #
    # - a swimmer row is a line opening with the marker, up to the swimmers of the relay event (4 for a 4x50, else
    #   +relay.swimmer_rows.count+);
    # - a line after a swimmer row, until the last swimmer, continues it (#continued?): its text is the rest of the name;
    #   after the last swimmer, so does a line of text only (the last name wrapped), until the team printed again (a
    #   line opening with the first words of the relay name: GoAndSwim prints the relay name again as the team, with
    #   the points, none for a no-show relay); no line continues a swimmer after that;
    # - the marker and the words in brackets are read and left out of the name;
    # - the values of the swimmer fields (the years) pair with the swimmers in print order, whatever their line, from the
    #   first line below the relay row on (#take_values!: a relay name wrapped to that line carries the first year);
    #   one more than the swimmers is unused.
    #
    # (0.20.47) With +relay.swimmer_rows.separator+ (DBMEETING "-") the members are printed on one line below the relay
    # row: InlineMembers reads them (#inline?, #read_inline), no line is a swimmer row.
    #
    class SwimmerRows
      # +unused+: the Array collecting the words no field takes (FieldSheet#unused); +relay+: false for an individual
      # record (no line of it is a swimmer line); +legs+: the swimmers of the relay event (4 for a 4x50) or nil;
      # +relay_name+: a Proc giving the text of the relay row read so far (marker mode: the team printed again).
      def initialize(profile:, unused:, relay: true, legs: nil, relay_name: nil)
        @profile = profile
        @unused = unused
        @relay = relay
        @relay_name = relay_name
        @rows = []
        @fields = profile.relay_swimmer_fields - [:name]
        @marker = profile.relay_swimmer_marker
        @inline = (InlineMembers.new(profile.relay_swimmer_separator) if relay && profile.relay_swimmer_separator)
        @limit = (legs if @marker && legs&.positive?) || profile.relay_swimmer_count
        @values = Hash.new { |hash, field| hash[field] = [] }
        @bracket = false
      end

      delegate :size, to: :@rows
      def full? = size >= @limit

      # True when +cells+ (LineCells of a relay continuation line) is a swimmer row.
      def row?(cells)
        return false if !@relay || @inline || full? || cells.text_cells.empty?
        return marked?(cells) if @marker

        valued?(cells) || aligned_name?(cells)
      end

      # True when +cells+ continues the last swimmer row of a relay whose rows open with the marker (see the class
      # notes): a swimmer row was read, the line does not open with the marker nor prints the team again (which ends
      # the swimmer rows), and the relay is not full or the line holds text only.
      def continued?(cells)
        return false unless marker? && @rows.any? && !@closed && !marked?(cells)

        if team_line?(cells)
          @closed = true # (the team printed again ends the swimmer rows, see the class notes)
          return false
        end

        !full? || text_only?(cells)
      end

      def text_only?(cells) = cells.typed_cells.empty? && cells.laps.empty? && cells.timing.empty?

      # True when +cells+ (a continuation line of a relay) is member text in separator mode (InlineMembers#line?).
      def inline?(cells) = !@inline.nil? && @inline.line?(cells)

      # Reads the member text +cells+ (#inline?) whole; => its words (all assigned).
      def read_inline(cells) = @inline.read(cells)

      # The leg times printed with the members in separator mode (InlineMembers#legs), else none.
      def inline_legs = @inline ? @inline.legs : []

      # Marker mode, before the first swimmer row: moves the swimmer-field values of the relay line +cells+ (below the
      # relay row) to their queue, out of the line; => the cells moved (none in the other modes or after a swimmer row).
      def take_values!(cells)
        return [] unless marker? && @rows.empty?

        taken = cells.typed_cells.select { |cell| cells.fields(cell.column).any? { |field| swimmer_value?(field, cell) } }
        taken.each { |cell| queue(cell, cells) }
        cells.cells.replace(cells.cells - taken)
        taken
      end

      # True when +cells+ is a swimmer row or continues one, in marker mode (its text is no text of the relay row's
      # columns: RecordBuilder keeps the left edges of those for the wrapped team).
      def marked_line?(cells) = marker? && (row?(cells) || continued?(cells))

      # True when +cells+ completes the last swimmer row (see the class notes).
      def tail?(cells)
        row = @rows.last
        return false unless row && values_only?(cells)

        free = @fields.reject { |field| row.key?(field) }
        cells.typed_cells.all? { |cell| (cells.fields(cell.column) & free).any? { |field| FieldTypes.accepts?(field, cell.text) } }
      end

      # Reads the swimmer row +cells+ (its name peeled of a trailing value by +sheet+, a FieldSheet).
      def read(cells, sheet)
        return (@rows << { name: [] }) && continue(cells) if @marker

        fields = {}
        text = cells.text_cells.flat_map { |cell| sheet.peel(cell, cells, target: fields, allowed: @profile.relay_swimmer_fields) }
        cells.typed_cells.each { |cell| take(cell, cells, fields) }
        @rows << fields.merge(name: text)
      end

      # Completes the last swimmer row with the tail line +cells+.
      def complete(cells) = cells.typed_cells.each { |cell| take(cell, cells, @rows.last) }

      # Adds the line +cells+ (#continued?) to the last swimmer row (its laps are read by Laps).
      def add(cells) = continue(cells)

      # The Records::RelaySwimmers read.
      def to_a
        return @inline.names.map { |name| Assembler.swimmer({ name: }) } if @inline

        rows.map { |fields| Assembler.swimmer(fields.transform_values { |words| words.map(&:text).join(' ') }) }
      end

      private

      def marker? = @relay && !@marker.nil?

      # Adds the line +cells+ to the last swimmer row (marker mode): its text to the name, but the marker and the words
      # in brackets (#leg_times); its swimmer-field values to their queue.
      def continue(cells)
        cells.drop_laps(leg_times(cells))
        cells.typed_cells.each { |cell| queue(cell, cells) }
      end

      # Reads the text words of +cells+ (#take_text) in print order with its lap timings, and returns the timings in
      # brackets under the name (no lap band): the first leg time, "( 00'38"09 )", the bracket possibly opened on the
      # line above or closed on the line below, repeats the relay's first lap: read, never a lap of the record.
      def leg_times(cells)
        laps = cells.laps.index_by(&:word)
        (cells.text_cells.flat_map(&:words) + laps.keys).sort_by(&:left).each_with_object([]) do |word, found|
          next take_text(word) unless laps.key?(word)

          found << word if @bracket && laps[word].band.nil?
        end
      end

      # The rows, each with the values of its rank in print order (marker mode).
      def rows
        return @rows unless @marker

        @rows.each_with_index.map do |row, index|
          @values.each_with_object(row.dup) { |(field, list), fields| fields[field] = list[index] if list[index] }
        end
      end

      def marked?(cells) = cells.line.words.first&.text == @marker

      # True when +cells+ holds a swimmer-field value in a column of that field or at the end of a name.
      def valued?(cells)
        cells.typed_cells.any? { |cell| swimmer_column?(cells, cell) } || cells.text_cells.any? { |cell| trailing_value?(cell.words) }
      end

      # True when +cells+ holds one text cell only, starting where the name of the last swimmer row starts (see the
      # class notes).
      def aligned_name?(cells)
        name = @rows.last&.dig(:name)&.first
        return false unless name && text_only?(cells) && cells.text_cells.one?

        (cells.line.left - name.left).abs <= Geometry::BandLayout::EDGE_TOLERANCE
      end

      # True when the text of +cells+ opens with the first words (two at most) of the relay name: the team printed again.
      def team_line?(cells)
        relay = @relay_name&.call.to_s.split
        text = cells.text_cells.flat_map(&:words).map(&:text)
        count = [2, relay.size, text.size].min
        count.positive? && text.first(count) == relay.first(count)
      end

      # A word of the text of a swimmer row (marker mode): the marker opening it and a bracketed group are read, the rest
      # is the name.
      def take_text(word)
        text = word.text
        opens = text.start_with?('(')
        @bracket = true if opens
        inside = @bracket || (text == @marker && @rows.last[:name].empty?)
        @bracket = false if text.end_with?(')')
        @rows.last[:name] << word unless inside || opens
      end

      def swimmer_value?(field, cell) = @fields.include?(field) && FieldTypes.accepts?(field, cell.text)

      def queue(cell, cells)
        field = cells.fields(cell.column).reverse.find { |name| swimmer_value?(name, cell) }
        return @unused.concat(cell.words) unless field && @values[field].size < @limit

        @values[field] << cell.words
      end

      # True when the line holds typed values and nothing else (no text, lap or timing).
      def values_only?(cells) = cells.text_cells.empty? && cells.laps.empty? && cells.timing.empty? && cells.typed_cells.any?

      def swimmer_column?(cells, cell) = cells.fields(cell.column).intersect?(@fields)

      # True when the last of +words+ is a value #read peels off the name (FieldSheet#peel starts there): a year-like
      # number inside a team name ("FITNESS CENTER 2021 SSD") is none.
      def trailing_value?(words)
        return false if words.size < 2

        !FieldSheet.peelable(words[-2], words[-1]).nil? && !Tokens.timing?(words[-1].text)
      end

      def take(cell, cells, fields)
        field = cells.fields(cell.column).reverse.find { |name| !fields.key?(name) && FieldTypes.accepts?(name, cell.text) }
        field ? fields[field] = cell.words : @unused.concat(cell.words)
      end
    end
  end
end
