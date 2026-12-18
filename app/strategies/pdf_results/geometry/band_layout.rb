# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::BandLayout
    #
    # The geometry rules behind ColumnBands:
    #
    # - columns: labels printed on lower header lines that overlap a label above stack in its column (name over team);
    #   one that overlaps nothing above starts a column of its own;
    # - refinement: a band takes the median left and right edges of its cells in the data rows (a cell = the words of
    #   one row overlapping the band, plus the words overlapping no band that follow them at a word-space distance, so
    #   that a team name running past its label counts whole; a word overlapping no band that joins no cell on its left
    #   starts a cell of the next band on its right when that one is a text band: Niagara centres the 'Società' label
    #   of its relay pages far right of the relay names, which start under nothing); the edge that varies less gives the alignment: an edge
    #   varies by the share of cells farther than EDGE_TOLERANCE from its median, and the two shares must differ by more
    #   than ALIGN_MARGIN (a few cells a long team name spills into do not make a column of times look like text), else
    #   the alignment is nil (fixed-width values such as '30.88', where either edge would do);
    # - layout: bands never overlap (an overlap is cut at the edge of the band whose alignment makes it meaningful, else
    #   in the middle), and a text band (aligned :left) extends to the start of the next band.
    #
    module BandLayout
      # Points: a cell edge farther than this from the median edge of its band varies.
      EDGE_TOLERANCE = 1.0
      # The share of varying edges must differ by more than this between the two sides to give an alignment.
      ALIGN_MARGIN = 0.25
      # A word overlapping no band joins the cell on its left when the gap is within this many median word heights
      # (a word space is 0.25-0.4 of the height on the season-262 PDFs; Calvino's lane-to-name gap is 0.54).
      JOIN_GAP = 0.45

      module_function

      # Groups header matches (LabelMatcher::Match, sorted by level then left) into columns, top label first.
      def columns(matches)
        result = []
        matches.each do |found|
          target = stack_target(result, found)
          target ? target << found : result << [found]
        end
        result.sort_by { |column| column.map(&:left).min }
      end

      # The column +found+ stacks into (the one it overlaps most among those with no label on its line), or nil.
      def stack_target(columns, found)
        target = columns.reject { |column| column.any? { |other| other.level == found.level } }
                        .max_by { |column| overlap(column, found) }
        target if target && overlap(target, found).positive?
      end

      # The overlap (points, 0.0 when none) of +found+ with the extent of +column+ (Arrays of things with left and
      # right edges: labels, bands).
      def overlap(column, found)
        [[column.map(&:right).max, found.right].min - [column.map(&:left).min, found.left].max, 0.0].max
      end

      # The cells of one data line: { Band => [left, right] }. The block gives the band of a word (or nil); +join_gap+ is
      # the widest gap (points) that lets a word overlapping no band join the cell on its left; +text_after+ (callable,
      # optional) gives the text band starting right of a word, for a word that joins no cell.
      def cells(line, join_gap, text_after: nil)
        result = {}
        current = nil
        line.words.each_with_index do |word, index|
          current = yield(word) || (current if current && word.left - line.words[index - 1].right <= join_gap)
          current ||= text_after&.call(word)
          widen(result, current, word) if current
        end
        result
      end

      def widen(cells, band, word)
        left, right = cells[band] || [word.left, word.right]
        cells[band] = [[left, word.left].min, [right, word.right].max]
      end

      # +band+ refined from its cells ([left, right] pairs); +forced+ keeps the configured alignment.
      def refined(band, cells, forced:)
        lefts = cells.map(&:first)
        rights = cells.map(&:last)
        align = forced ? band.align : alignment(varying(lefts), varying(rights))
        band.with(left: median(lefts), right: median(rights), align:)
      end

      def alignment(varying_lefts, varying_rights)
        return :left if varying_rights - varying_lefts > ALIGN_MARGIN
        return :right if varying_lefts - varying_rights > ALIGN_MARGIN

        nil
      end

      def median(values)
        sorted = values.sort
        middle = sorted.size / 2
        sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
      end

      # The share of +values+ farther than EDGE_TOLERANCE from their median.
      def varying(values)
        center = median(values)
        values.count { |value| (value - center).abs > EDGE_TOLERANCE }.fdiv(values.size)
      end

      # The bands sorted by left, without overlaps, text bands extended to the next band.
      def layout(bands)
        sorted = bands.sort_by { |band| [band.left, band.right] }
        edges = sorted.map { |band| [band.left, band.right] }
        sorted.each_cons(2).with_index { |(band, following), index| cut!(band, following, edges[index], edges[index + 1]) }
        extend_text!(sorted, edges)
        sorted.each_with_index.map { |band, index| band.with(left: edges[index][0], right: edges[index].max) }
      end

      # Every text band (but the last one) ends where the next band starts.
      def extend_text!(sorted, edges)
        edges.each_cons(2).with_index { |(band_edges, following_edges), index| band_edges[1] = following_edges[0] if sorted[index].text? }
      end

      def cut!(band, following, edges, following_edges)
        cut = cut_point(band, following, edges, following_edges)
        edges[1] = following_edges[0] = cut if cut
      end

      # Where two overlapping bands meet (nil when they do not overlap): at the start of +following+ when only the end
      # of +band+ is loose (text), at the end of +band+ when only the start of +following+ is loose (right-aligned),
      # else in the middle of the overlap.
      def cut_point(band, following, edges, following_edges)
        overlap_end = [edges[1], following_edges[1]].min
        return if overlap_end <= following_edges[0]

        loose_end = band.align == :left
        loose_start = following.align == :right
        return following_edges[0] if loose_end && !loose_start
        return overlap_end if loose_start && !loose_end

        (following_edges[0] + overlap_end) / 2.0
      end

      private_class_method :stack_target, :widen, :alignment, :varying, :cut!, :extend_text!, :cut_point
    end
  end
end
