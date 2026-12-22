# frozen_string_literal: true

module PdfResults
  class RecordReader
    class LineCells
      #
      # = PdfResults::RecordReader::LineCells::LooseNation
      #
      # The nation code of a line whose header has no column for it (mixed into LineCells; 0.20.55): with
      # +nation_or_category+ in +record.peel+ and no nation label in the header, it is taken out of the line before the
      # words are sorted into cells (LineCells#nation), so it never ends in the team:
      #
      # - the team has a column of its own: the first word of that column ("ITA  BOLZANO NUOTO": NIAGARA, the sprint
      #   pages of the natatoria.com layout), else the code printed alone;
      # - the team is stacked under the name: the code printed alone where no text column is (under the year: NIAGARA, the
      #   lap pages), else the last word of the text ("Tri-X Kufstein Schwimmverein  GER", a long team reaching the code;
      #   GoAndSwim, after the name).
      #
      # A code always stands apart from the word next to it (FieldSheet.apart?): the "ASD" closing a team that runs into
      # the year column and a last name such as "DAL PIVA" are no codes; nor is a status ("ASS", "SQU").
      #
      module LooseNation
        FIELDS = %i[nation nation_or_category].freeze

        private

        # +assigned+ ({ Band => [Word] }) without the nation code of the line, kept as #nation.
        def take_nation(assigned)
          return assigned if all_fields.intersect?(FIELDS)

          @nation = own_team_column? ? edge_nation(assigned) || lone_nation(assigned) : lone_nation(assigned) || edge_nation(assigned)
          return assigned unless nation

          used << nation
          assigned.transform_values { |words| words - [nation] }
        end

        def own_team_column? = stacks.any? { |fields| fields.first == :team }

        # The code printed alone, in a column that is no text or in none.
        def lone_nation(assigned)
          words = @bands.unassigned(line) + assigned.flat_map { |band, found| text_column?(band) ? [] : found }
          words.sort_by(&:left).find { |word| nation_code?(word) && apart_from_text?(word) }
        end

        # The code printed at the edge of the team's text: before it in a column of its own, else after it.
        def edge_nation(assigned)
          words = assigned.find { |band, found| fields(band).include?(:team) && found.size > 1 }&.last
          return unless words

          word, pair = own_team_column? ? [words.first, words.first(2)] : [words.last, words.last(2)]
          word if nation_code?(word) && FieldSheet.apart?(*pair)
        end

        def nation_code?(word) = FieldTypes.strong_type(word.text) == :nation && Tokens.status(word.text).nil?

        # True when +word+ stands apart from the word printed before it on the line, if any.
        def apart_from_text?(word)
          previous = line.words.select { |other| other.left < word.left }.max_by(&:left)
          previous.nil? || FieldSheet.apart?(previous, word)
        end
      end
    end
  end
end
