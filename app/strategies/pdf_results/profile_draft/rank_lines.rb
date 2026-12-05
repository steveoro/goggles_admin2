# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::RankLines
    #
    # Tells the lines that look like a result row whatever the profile: the first word is a rank, '-' or an out-of-race
    # marker followed further on by a timing or a status, or the first word is itself a status (FICR prints 'NP' in the
    # rank column of a row with no time). Used by the draft (which lines are data), by ProfileTrial (an estimate of the
    # results a profile should read) and by ProfileAssist (the sample page with the most rows).
    #
    module RankLines
      module_function

      # True when +line+ (a Geometry::Line) looks like a result row.
      def row?(line)
        words = line.words
        return false if words.size < 2

        first = words.first.text
        return true if Tokens.status(first) && Tokens.type_of(first) == :status

        RecordReader::FieldTypes.rank?(first) && words.drop(1).any? { |word| outcome?(word.text) }
      end

      # The number of row lines among +lines+.
      def count(lines) = lines.count { |line| row?(line) }

      # A timing or a status token.
      def outcome?(text) = Tokens.timing?(text) || !Tokens.status(text).nil?
    end
  end
end
