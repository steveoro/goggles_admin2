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
    #   words in brackets, a leg time or the word of a disqualified member ("(SQUAL.)"), are left out of the name;
    # - the leg time in a member's brackets, "00 29 24" (#legs, kept as printed: Tokens.lap_hundredths reads it), is the
    #   member's leg: RecordBuilder gives the legs to the record's Laps when the relay prints no laps line (Toscana
    #   2020: the brackets are its only splits).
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
      def names = members.map(&:first)

      # The leg time of each member (#names order): the digits in its brackets as printed ("00 29 24"; digits making no
      # time, "00 36 100", for the lap solver to flag them); nil for a word ("SQUAL.") or nothing in the brackets.
      def legs = members.map { |_name, leg| leg if leg.match?(/\A[\d ]+\z/) }

      private

      # => [[name, text in its brackets], ...] in print order, the members with no name left out.
      def members
        inside = false
        list = @words.each_with_object([[[], []]]) do |word, acc|
          text = word.text
          inside ||= text.start_with?('(')
          next inside = !acc.last.last.push(text).last.end_with?(')') if inside

          acc << [[], []] if text.start_with?(@separator)
          rest = text.delete_prefix(@separator)
          acc.last.first << rest unless rest.empty?
        end
        list.filter_map { |name, leg| [name.join(' '), leg.join(' ').delete('()')] if name.any? }
      end
    end
  end
end
