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
      # A word with a letter in an +ignore+ column joins the run of rejected words it goes on with (a DSQ note FICR
      # prints from the timing column across its empty points columns stays whole); alone, it is dropped as before.
      #
      # A record mark no band takes, printed alone past the start of the timing column (Tokens.record_mark?: the "RI" FIN
      # prints after the points of a row that set an Italian record) is used and dropped: no part of a team or a note.
      #
      module Spilling
        private

        # Spills the runs of the +rejected+ words and of the lettered words of ignore columns (+soft+): a run made only
        # of the latter is used and dropped.
        def spill_runs(rejected, soft)
          runs((rejected + soft).sort_by(&:left)).each do |run|
            run.all? { |word| soft.include?(word) } ? used.concat(run) : spill(run)
          end
        end

        # Groups words into runs of neighbours: no band in between, no gap wider than RUN_GAP word heights.
        def runs(words)
          words.slice_when do |previous, word|
            word.left - previous.right > RUN_GAP * previous.height || @bands.bands.any? { |band| band.left >= previous.right && band.right <= word.left }
          end.to_a
        end

        # Moves +run+ to a column, or holds it as a note (see the class notes).
        def spill(run, notes: true)
          return used.concat(run) if record_mark?(run)
          return @notes << run if notes && trailing_text?(run)

          run.size == 1 ? spill_word(run.first) : spill_to(text_target(run), run)
        end

        def letters?(run) = run.any? { |word| word.text.match?(/\p{L}/) }

        # True when +run+ is a single record mark at or past the left edge of the timing column.
        def record_mark?(run)
          timing = @bands.bands.find { |band| fields(band).first == :timing }
          run.size == 1 && Tokens.record_mark?(run.first.text) && !timing.nil? && run.first.left >= timing.left
        end

        # True when +run+ starts within or after the timing column (or starts in the empty space right before it, past
        # the end of the column on its left, and reaches into it: FICR right-aligns a long note to the page margin, so
        # that it starts before 'Arrivo'; a FIN team printed on an unranked row past NAZ ends far before ARRIVO), holds a
        # letter (words, not a bracketed time) and no typed token (a time, a year, a code...).
        def trailing_text?(run)
          timing = @bands.bands.find { |band| fields(band).first == :timing }
          timing && trailing_position?(run, timing) && letters?(run) &&
            run.none? { |word| FieldTypes.strong_type(word.text) || Tokens.out_of_race?(word.text) }
        end

        def trailing_position?(run, timing)
          run.first.left >= timing.left || (run.first.left >= note_start(timing) && run.last.right > timing.left)
        end

        # The right edge of the column left of the timing one (its left edge when there is none).
        def note_start(timing)
          @bands.bands.map(&:right).select { |right| right <= timing.left + 0.001 }.max || timing.left
        end

        # A single word: an out-of-race marker, else a value for a free label of a column on its left (placed, with no
        # :spill note, when that is a stacked label of the column: the NAZ under ANNO of a 1500 m header, printed under
        # the lap labels; or when the word touches the column: within RUN_GAP word heights of its right edge, as the
        # right-aligned nation of a FICR relay swimmer just past 'Naz'), else a text spill.
        def spill_word(word)
          return mark(word) if Tokens.out_of_race?(word.text)

          column = typed_target(word)
          return spill_to(column || text_target([word]), [word]) unless column && (stacked_label?(column, word) || touching?(column, word))

          add_cell(column, [word], spilled: true)
        end

        def touching?(column, word) = word.left - column.right <= RUN_GAP * word.height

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
