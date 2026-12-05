# frozen_string_literal: true

module PdfResults
  class RecordReader
    class LineCells
      #
      # = PdfResults::RecordReader::LineCells::Straddle
      #
      # Moves a word of a text band reaching into the typed band on its right (a right-aligned "13" under BATT whose
      # left edge passes the end of the team column) to that band, when the band takes its value. Band refinement
      # cannot do it: a column with few two-digit heats is not :right aligned, and widening the bands it leaves nil
      # aligned breaks the stacked columns of other layouts.
      #
      module Straddle
        module_function

        # +assigned+ ({ Band => [Word] }, ColumnBands#assign) with the straddling words moved; +cells+: the LineCells
        # (for #text_column? and #fields).
        def call(assigned, cells)
          assigned.each_key.select { |band| cells.text_column?(band) }.each do |band|
            assigned[band].select { |word| word.right > band.right }.each do |word|
              target = target(assigned.keys, band, word, cells)
              next unless target

              assigned[band] -= [word]
              assigned[target] = (assigned[target] + [word]).sort_by(&:left)
            end
          end
          assigned
        end

        # The typed band on the right of +band+ where +word+ ends, when it takes the value.
        def target(bands, band, word, cells)
          found = bands.find { |other| other.left > band.left && other.left < word.right && word.right <= other.right + 0.5 }
          found if found && !cells.text_column?(found) && cells.fields(found).any? { |field| FieldTypes.accepts?(field, word.text) }
        end
      end
    end
  end
end
