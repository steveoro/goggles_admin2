# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::WholeName
    #
    # The whole form of two names of one swim, one the start of the other (used by EventBook#whole_name): after a cut
    # inside a word, the rest of that word and the words after it that read as a name ("... MG" / "... MGM S
    # frazionista" give "... MGM S"); after a space, the longer form only when what it adds is made of words (#name_tail?)
    # and is not one of the relay's swimmers glued to the cell (#leg_tail?: Flegreo 2024, "Caravaggio S.V. Aqua ssd" /
    # "Caravaggio S.V. Aqua ssd <SURNAME Name>"). Two names equal apart from case keep the first copy's.
    #
    module WholeName
      module_function

      # +name+: the first copy's form, +other+: the second's; +legs+: the relay swimmers' names, in capitals.
      def call(name, other, legs: [])
        return name if name.size == other.size

        shorter, longer = [name, other].sort_by(&:size)
        tail = longer[shorter.size..]
        upper = !shorter.match?(/[[:lower:]]/)
        return (name_tail?(tail, upper:) && !leg_tail?(tail, legs) ? longer : shorter) if tail.start_with?(' ')

        rest, *words = tail.split
        [shorter + rest.to_s, *words.take_while { |word| name_tail?(word, upper:) }].join(' ')
      end

      # True when +tail+ starts with the name of one of +legs+ (relay swimmers' names in capitals), or is one cut short.
      def leg_tail?(tail, legs)
        text = tail.squish.upcase
        legs.any? { |leg| text.start_with?(leg) || (text.size >= Tokens::CUT_NAME_MIN && leg.start_with?(text)) }
      end

      # True when +tail+ (what a longer name adds) is made of letters only (dots, apostrophes and hyphens allowed), with
      # no out-of-race marker or status in it, and in capitals after a name in capitals (+upper+: a lower-case word
      # there is a label glued to the cell, "... SSD frazionista").
      def name_tail?(tail, upper:)
        return false if upper && tail.match?(/[[:lower:]]/)

        tail.split.all? { |word| word.match?(/\A[[:alpha:]'’.-]+\z/) && !Tokens.out_of_race?(word) && Tokens.status(word).nil? }
      end
    end
  end
end
