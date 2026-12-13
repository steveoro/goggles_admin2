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
    #   have none;
    # - a tail line holds no text, only values of swimmer fields the last swimmer row lacks: it completes that row (FICR
    #   prints the year of each relay swimmer on the line below the name);
    # - the values go to the fields of the swimmer by column (the lower label first: NAZ over ANNO); what fits no free
    #   field is unused.
    #
    class SwimmerRows
      # +unused+: the Array collecting the words no field takes (FieldSheet#unused).
      def initialize(profile:, unused:)
        @profile = profile
        @unused = unused
        @rows = []
        @fields = profile.relay_swimmer_fields - [:name]
      end

      delegate :size, to: :@rows
      def full? = size >= @profile.relay_swimmer_count

      # True when +cells+ (LineCells of a relay continuation line) is a swimmer row.
      def row?(cells)
        return false if full? || cells.text_cells.empty?

        cells.typed_cells.any? { |cell| swimmer_column?(cells, cell) } || cells.text_cells.any? { |cell| trailing_value?(cell.words) }
      end

      # True when +cells+ completes the last swimmer row (see the class notes).
      def tail?(cells)
        row = @rows.last
        return false unless row && values_only?(cells)

        free = @fields.reject { |field| row.key?(field) }
        cells.typed_cells.all? { |cell| (cells.fields(cell.column) & free).any? { |field| FieldTypes.accepts?(field, cell.text) } }
      end

      # Reads the swimmer row +cells+ (its name peeled of a trailing value by +sheet+, a FieldSheet).
      def read(cells, sheet)
        fields = {}
        text = cells.text_cells.flat_map { |cell| sheet.peel(cell, cells, target: fields, allowed: @profile.relay_swimmer_fields) }
        cells.typed_cells.each { |cell| take(cell, cells, fields) }
        @rows << fields.merge(name: text)
      end

      # Completes the last swimmer row with the tail line +cells+.
      def complete(cells) = cells.typed_cells.each { |cell| take(cell, cells, @rows.last) }

      # The Records::RelaySwimmers read.
      def to_a = @rows.map { |fields| Assembler.swimmer(fields.transform_values { |words| words.map(&:text).join(' ') }) }

      private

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
