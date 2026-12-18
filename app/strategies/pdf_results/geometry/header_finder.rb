# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::HeaderFinder
    #
    # Finds the header blocks of a results table (used by ColumnBands): the lines whose words are mostly profile labels
    # (LabelMatcher tells which words are labels).
    #
    # A header block starts on a line with at least MIN_MATCHES labels (one of them not a lap label) covering at least
    # MIN_COVERAGE of its words. It goes on with the following lines of the same page, each within LINE_GAP median word
    # heights of the previous one and covered as much by the labels of the whole block; one line covered less in between
    # is kept when the line after it qualifies. A line made only of labels the block does not hold yet goes on with it up
    # to LABEL_LINE_GAP median word heights below (FIN prints SOCIETA' alone under the header, farther down on the pages
    # that start with the header); lap labels among them only when the block holds lap labels already (Niagara prints
    # the later lap labels of its 800 and 1500 m under the header, in lines of their own, the last one 2.7 word heights
    # down: ColumnBands reads them as lap rows).
    #
    class HeaderFinder
      MIN_MATCHES = 2
      MIN_COVERAGE = 0.5
      LINE_GAP = 2.5
      LABEL_LINE_GAP = 3.5

      # +lines+: the header lines, top to bottom; +matches+: Array<LabelMatcher::Match>.
      Header = Data.define(:lines, :matches)

      # (See LabelMatcher for +labels+ and +lap_label+.)
      def initialize(labels:, lap_label: nil)
        @matcher = LabelMatcher.new(labels:, lap_label:)
      end

      # Every header block of +lines+ (Array<Line>), top to bottom: Array<Header>.
      def call(lines)
        headers = []
        index = 0
        while index < lines.size
          header = seed?(lines[index]) ? grow(lines, index) : nil
          headers << header if header
          index += header ? header.lines.size : 1
        end
        headers
      end

      private

      def seed?(line)
        matches = @matcher.call([line])
        matches.size >= MIN_MATCHES && !matches.all?(&:lap?) && coverage(line, matches) >= MIN_COVERAGE
      end

      # The header block starting at lines[first].
      def grow(lines, first)
        block = [lines[first]]
        while (added = next_lines(lines, first + block.size, block))
          block.concat(added)
        end
        Header.new(lines: block, matches: @matcher.call(block))
      end

      # The next line (or the next two, when only the second one is covered enough) going on with the block, or nil.
      def next_lines(lines, index, block)
        candidate = lines[index]
        return (new_labels_line?(block, candidate) ? [candidate] : nil) unless continues?(block.last, candidate)
        return [candidate] if covered?(block + [candidate])

        after = lines[index + 1]
        [candidate, after] if continues?(candidate, after) && covered?(block + [candidate, after])
      end

      def continues?(previous, line, gap = LINE_GAP)
        line && line.page == previous.page && (line.center_y - previous.center_y) <= gap * LineBuilder.median_height(line.words)
      end

      # True when +line+ lies within LABEL_LINE_GAP of the block and each of its words belongs to a label of its own that
      # the block does not hold yet (a label printed again, 'POS#2', is held already; see #new_labels? for lap labels).
      def new_labels_line?(block, line)
        return false unless continues?(block.last, line, LABEL_LINE_GAP)

        own = @matcher.call(block + [line]).select { |match| match.words.all? { |word| line.words.include?(word) } }
        own.any? && coverage(line, own) >= 1.0 && new_labels?(block, own)
      end

      # True when none of +matches+ is a label +block+ holds already, nor a lap label unless the block holds lap labels.
      def new_labels?(block, matches)
        held = @matcher.call(block)
        keys = held.map { |match| base_key(match) }
        laps = held.any?(&:lap?)
        matches.none? { |match| keys.include?(base_key(match)) || (match.lap? && !laps) }
      end

      def base_key(match) = match.key.to_s.sub(/#\d+\z/, '')

      def covered?(block) = coverage(block.last, @matcher.call(block)) >= MIN_COVERAGE

      def coverage(line, matches)
        used = matches.flat_map(&:words)
        line.words.count { |word| used.include?(word) }.fdiv(line.words.size)
      end
    end
  end
end
