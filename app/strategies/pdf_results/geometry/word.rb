# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::Word
    #
    # One word of a PDF page as `pdftotext -tsv` prints it: its box in PDF points (origin at the top left corner of the
    # page, y growing downwards) and its text exactly as printed.
    #
    # - <tt>page</tt>: 1-based page number;
    # - <tt>left</tt>, <tt>top</tt>, <tt>width</tt>, <tt>height</tt>: Floats.
    #
    Word = Data.define(:page, :left, :top, :width, :height, :text)

    # (Reopened to add the constants and the helpers.)
    class Word
      # A box this much taller than wide is drawn vertically (rotated margin text)...
      ROTATION_RATIO = 1.8
      # ...but only when it holds at least this many characters: narrow upright glyphs such as a rank '1', a dash or
      # 'Il' are taller than 1.8 times their width too, while rotated text needs about three characters to get there.
      # (Checked on every page of the season-262 PDFs: only Niagara's margin text qualifies.)
      ROTATION_MIN_CHARS = 3

      # True for a box (a word or a whole text line) of the given size and character count drawn vertically.
      def self.rotated_box?(width, height, chars)
        height > ROTATION_RATIO * width && chars >= ROTATION_MIN_CHARS
      end

      def right = left + width
      def bottom = top + height
      def center_x = left + (width / 2.0)
      def center_y = top + (height / 2.0)

      # True for a word drawn vertically (see ROTATION_RATIO and ROTATION_MIN_CHARS).
      def rotated?
        self.class.rotated_box?(width, height, text.to_s.strip.length)
      end

      # Horizontal overlap in points (never negative) between this word and the span from +from_x+ to +to_x+.
      def overlap(from_x, to_x)
        [[right, to_x].min - [left, from_x].max, 0.0].max
      end

      def to_s = "#{text}[#{left.round(1)}-#{right.round(1)}]"
    end
  end
end
