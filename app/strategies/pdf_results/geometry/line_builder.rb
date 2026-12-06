# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::LineBuilder
    #
    # Groups words into visual lines by their vertical centre, whatever order pdftotext gave them in (the TSV order is not
    # the row order: FICR prints in column-flow order, and FIN heat sheets interleave rows too).
    #
    # Measured on the season-262 PDFs: the centres of the words of one row spread at most 1.4pt, the next row is at least
    # 7.3pt away, while neither +top+ nor +bottom+ alone keeps a row together (fonts of different sizes). Words sorted by
    # centre join the current line while their centre is within TOLERANCE x the median word height of the page from the
    # running mean centre of that line.
    #
    module LineBuilder
      TOLERANCE = 0.35
      FALLBACK_HEIGHT = 8.0

      module_function

      # Returns the Lines of the given words (of one or more pages), page by page and top to bottom, each with its words
      # sorted by +left+.
      def call(words)
        words.group_by(&:page).sort.flat_map do |page, page_words|
          clusters(page_words).map { |cluster| Line.new(page:, words: cluster) }
        end
      end

      # The words of one page grouped by vertical centre, top to bottom.
      def clusters(words)
        tolerance = TOLERANCE * median_height(words)
        result = []
        mean = nil
        words.sort_by { |word| [word.center_y, word.left] }.each do |word|
          if mean && (word.center_y - mean) <= tolerance
            result.last << word
            mean += (word.center_y - mean) / result.last.size
          else
            result << [word]
            mean = word.center_y
          end
        end
        result
      end

      # Median height of the words (FALLBACK_HEIGHT when there is none).
      def median_height(words)
        heights = words.map(&:height).select(&:positive?).sort
        return FALLBACK_HEIGHT if heights.empty?

        heights[heights.size / 2]
      end

      private_class_method :clusters
    end
  end
end
