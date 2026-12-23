# frozen_string_literal: true

module PdfResults
  class RecordReader
    class RecordBuilder
      #
      # = PdfResults::RecordReader::RecordBuilder::Notes
      #
      # The DSQ note of a record (mixed into RecordBuilder, see its class notes): a note line of its own (#note_line?,
      # #read_note), or the text printed within or after the timing column (#trailing_note), each over one line or more.
      #
      module Notes
        # (pt) How far the second line of a note may start from the note's first line (#note_line?).
        NOTE_WRAP = 3.0

        private

        # True when +cells+ (line +index+) is a note line: a line with no timing and no typed value but in a spill (a DSQ
        # note reaching under NAZ), after a record with a status (or in an unranked section), when the record has no note
        # yet; or the line right below a note line starting where the note starts, within NOTE_WRAP (a note printed over
        # two lines: GoAndSwim "- Cambio anticipato del terzo" / "frazionista", its hanging "-" 2.2 pt left of the second
        # line; FIN indents a note 30 pt right of the line above it). A relay swimmer row is never a note, nor the wrapped
        # text of a column (#wrapped?), nor a line holding its note within or after the timing column (LineCells#notes:
        # #trailing_note takes it).
        def note_line?(cells, index)
          return false if index.zero? || cells.valued? || @swimmers.marked_line?(cells)
          return near?(cells.line.left, @note_left, NOTE_WRAP) if @note_at == index - 1

          note_open? && status? && !wrapped?(cells) && !@swimmers.row?(cells)
        end

        # True when the profile reads DSQ notes and the record has none yet.
        def note_open? = @profile.continuation(:note) == :dsq_reason && @sheet[:dsq_reason].nil?

        # True when every text cell of the line starts where the last text of its column read for the record starts
        # (within BandLayout::EDGE_TOLERANCE): the wrap of a left-aligned text.
        def wrapped?(cells)
          texts = cells.text_cells
          texts.any? && texts.all? { |cell| !cell.spilled && near?(cell.left, @text_lefts[cell.column], Geometry::BandLayout::EDGE_TOLERANCE) }
        end

        # True when +left+ is within +tolerance+ of +reference+ (none: false).
        def near?(left, reference, tolerance) = !reference.nil? && (left - reference).abs <= tolerance

        def status? = %i[timing rank].any? { |field| Tokens.status(@sheet[field]) } || @context.unranked

        # True when the cells of the line print a status in the timing or in the rank column.
        def line_status?(cells)
          cells.timing.any? { |word| Tokens.status(word.text) } ||
            cells.cells.any? { |cell| cells.fields(cell.column).first == :rank && Tokens.status(cell.text) }
        end

        # The text held by +cells+ (line +index+) as a note (LineCells#notes): the DSQ note of a record with a status, or the
        # rest of the one held by the line above when the line holds nothing else; else spilled.
        def trailing_note(cells, index)
          return if cells.notes.empty?

          goes_on = @trailing_at == index - 1 && cells.empty?
          return cells.spill_notes! unless goes_on || (note_open? && (status? || line_status?(cells)))

          @trailing_at = index
          add_note(cells.notes.flatten)
        end

        def read_note(cells, index)
          @note_left = cells.line.left unless @note_at == index - 1
          add_note(cells.line.words)
          @note_at = index
        end

        def add_note(words)
          @sheet.values[:dsq_reason] = Array(@sheet.values[:dsq_reason]) + words
          @words.concat(words)
        end
      end
    end
  end
end
