# frozen_string_literal: true

module PdfResults
  class RecordReader
    class LineCells
      #
      # = PdfResults::RecordReader::LineCells::Spilling
      #
      # Where the words no band takes go (mixed into LineCells, see its class notes): by runs of neighbouring words, to a
      # free typed label on their left, a text column on their left (runs with a letter only), the held notes, the
      # out-of-race markers, the leading words or the unused ones.
      #
      module Spilling
        private

        # Groups words into runs of neighbours: no band in between, no gap wider than RUN_GAP word heights.
        def runs(words)
          words.slice_when do |previous, word|
            word.left - previous.right > RUN_GAP * previous.height || @bands.bands.any? { |band| band.left >= previous.right && band.right <= word.left }
          end.to_a
        end

        # Moves +run+ to a column, or holds it as a note (see the class notes).
        def spill(run, notes: true)
          return @notes << run if notes && trailing_text?(run)

          run.size == 1 ? spill_word(run.first) : spill_to(text_target(run), run)
        end

        def letters?(run) = run.any? { |word| word.text.match?(/\p{L}/) }

        # True when +run+ starts within or after the timing column, holds a letter (words, not a bracketed time) and no
        # typed token (a time, a year, a code...).
        def trailing_text?(run)
          timing = @bands.bands.find { |band| fields(band).first == :timing }
          timing && run.first.left >= timing.left && letters?(run) &&
            run.none? { |word| FieldTypes.strong_type(word.text) || Tokens.out_of_race?(word.text) }
        end

        # A single word: an out-of-race marker, else a value for a free label of a column on its left (placed, with no
        # :spill note, when that is a stacked label of the column: the NAZ under ANNO of a 1500 m header, printed under
        # the lap labels), else a text spill.
        def spill_word(word)
          return mark(word) if Tokens.out_of_race?(word.text)

          column = typed_target(word)
          return spill_to(column || text_target([word]), [word]) unless column && stacked_label?(column, word)

          add_cell(column, [word], spilled: true)
        end

        def mark(word)
          @markers << word
          used << word
        end

        # Adds +run+ to +column+ with a :spill note; with no column, to the leading words or the unused ones.
        def spill_to(column, run)
          return (leading?(run.last) ? leading : unused).concat(run) unless column

          add_cell(column, run, spilled: true)
          @spills << "#{run.map(&:text).join(' ')} -> #{column.key}"
        end

        # True when the label of +column+ taking +word+ is not its top one.
        def stacked_label?(column, word)
          fields(column).index(FieldTypes.field_for(FieldTypes.strong_type(word.text), fields(column))).to_i.positive?
        end

        # The nearest column on the left of +word+ taking its strong type and still empty on this line.
        def typed_target(word)
          type = FieldTypes.strong_type(word.text)
          return unless type && type != :timing

          columns_left_of(word).find { |column| free_label?(column) && FieldTypes.field_for(type, fields(column)) }
        end

        # The nearest text column on the left of +run+, when the run holds a letter (a bracketed time printed past the
        # points of a disqualified relay is no part of a name).
        def text_target(run) = letters?(run) ? columns_left_of(run.first).find { |column| text_column?(column) } : nil

        # True when the column has fewer cells on this line than labels (a stacked label still free).
        def free_label?(column) = cells.count { |cell| cell.column == column } < fields(column).size

        # True when +word+ lies left of the first text column.
        def leading?(word)
          first_text = @bands.bands.find { |band| text_column?(band) }
          !first_text.nil? && word.right <= first_text.left
        end

        def columns_left_of(word)
          @bands.bands.select { |band| band.left < word.left && !band.lap? }.sort_by { |band| -band.left }
        end
      end
    end
  end
end
