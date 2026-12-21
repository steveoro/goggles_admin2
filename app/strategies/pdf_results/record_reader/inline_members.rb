# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::InlineMembers
    #
    # (0.20.47) The members of a relay printed on one line below the relay row (+relay.swimmer_rows.separator+, used by
    # SwimmerRows): DBMEETING "SURNAME Name (00 33 41) - SURNAME Name (00 40 66) - ...", wrapping onto the next line in a
    # name or in a time.
    #
    # - every line of the relay starting left of the name column (#line?) is member text, read whole (#read: its words are
    #   assigned, none goes to a column); a wrapped team, printed under the name column, is none;
    # - the members are that text in print order, split at the separator word (or a word opening with it, "-NAME"); the
    #   words in brackets, a leg time or the word of a disqualified member ("(SQUAL.)"), are read and left out.
    #
    class InlineMembers
      def initialize(separator)
        @separator = separator
        @words = []
      end

      # True when +cells+ (a continuation line of a relay) starts left of the name column.
      def line?(cells)
        name_left = cells.left_of(:name)
        !name_left.nil? && cells.line.words.any? && cells.line.left < name_left - Geometry::BandLayout::EDGE_TOLERANCE
      end

      # Reads the member text +cells+ whole; => its words.
      def read(cells) = cells.line.words.sort_by(&:left).tap { |words| @words.concat(words) }

      # The member names read, in print order.
      def names
        inside = false
        names = @words.each_with_object([[]]) do |word, list|
          text = word.text
          inside ||= text.start_with?('(')
          next inside = !text.end_with?(')') if inside

          list << [] if text.start_with?(@separator)
          rest = text.delete_prefix(@separator)
          list.last << rest unless rest.empty?
        end
        names.map { |words| words.join(' ') }.reject(&:empty?)
      end
    end
  end
end
