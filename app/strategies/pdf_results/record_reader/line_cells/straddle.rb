# frozen_string_literal: true

module PdfResults
  class RecordReader
    class LineCells
      #
      # = PdfResults::RecordReader::LineCells::Straddle
      #
      # Moves a word of a text band reaching into the typed band on its right (a right-aligned "13" under BATT whose
      # left edge passes the end of the team column) to that band, when a label of the band left free by the band's own
      # words on the line takes its value (a long team ending in "SSD" just past the end of its column, before the "ITA"
      # of a stacked ANNO / NAZ column, stays in the team: NAZ is taken). Band refinement cannot do it: a column with few
      # two-digit heats is not :right aligned, and widening the bands it leaves nil aligned breaks the stacked columns
      # of other layouts.
      #
      module Straddle
        module_function

        # +assigned+ ({ Band => [Word] }, ColumnBands#assign) with the straddling words moved; +cells+: the LineCells
        # (for #text_column? and #fields).
        def call(assigned, cells)
          assigned.each_key.select { |band| cells.text_column?(band) }.each do |band|
            assigned[band].select { |word| word.right > band.right }.each do |word|
              target = target(assigned, band, word, cells)
              next unless target

              assigned[band] -= [word]
              assigned[target] = (assigned[target] + [word]).sort_by(&:left)
            end
          end
          assigned
        end

        # The typed band on the right of +band+ where +word+ ends, when a label it has free takes the value.
        def target(assigned, band, word, cells)
          found = assigned.keys.find { |other| other.left > band.left && other.left < word.right && word.right <= other.right + 0.5 }
          found if found && !cells.text_column?(found) && free_fields(assigned[found], cells.fields(found)).any? { |field| FieldTypes.accepts?(field, word.text) }
        end

        # The labels of a column (+fields+, stack order) its own +words+ on the line leave free (each word takes the
        # first free label accepting it).
        def free_fields(words, fields)
          words.each_with_object(fields.dup) do |word, free|
            taken = free.index { |field| FieldTypes.accepts?(field, word.text) }
            free.delete_at(taken) if taken
          end
        end
      end
    end
  end
end
