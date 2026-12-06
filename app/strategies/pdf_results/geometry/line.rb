# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::Line
    #
    # One visual text line of a page (built by LineBuilder): its words, always sorted by +left+.
    #
    Line = Data.define(:page, :words)

    # (Reopened to add the helpers.)
    class Line
      def initialize(page:, words:)
        super(page:, words: words.sort_by { |word| [word.left, word.top] }.freeze)
      end

      # Mean vertical centre of the words.
      def center_y = words.sum(&:center_y) / words.size
      def left = words.first.left
      def right = words.map(&:right).max
      def top = words.map(&:top).min
      def bottom = words.map(&:bottom).max

      # The words joined by one space.
      def text = words.map(&:text).join(' ')

      def to_s = text
    end
  end
end
