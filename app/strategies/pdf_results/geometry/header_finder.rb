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
    # is kept when the line after it qualifies.
    #
    class HeaderFinder
      MIN_MATCHES = 2
      MIN_COVERAGE = 0.5
      LINE_GAP = 2.5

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
        return unless continues?(block.last, candidate)
        return [candidate] if covered?(block + [candidate])

        after = lines[index + 1]
        [candidate, after] if continues?(candidate, after) && covered?(block + [candidate, after])
      end

      def continues?(previous, line)
        line && line.page == previous.page && (line.center_y - previous.center_y) <= LINE_GAP * LineBuilder.median_height(line.words)
      end

      def covered?(block) = coverage(block.last, @matcher.call(block)) >= MIN_COVERAGE

      def coverage(line, matches)
        used = matches.flat_map(&:words)
        line.words.count { |word| used.include?(word) }.fdiv(line.words.size)
      end
    end
  end
end
