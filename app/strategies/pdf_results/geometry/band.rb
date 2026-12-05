# frozen_string_literal: true

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::Band
    #
    # One column of a results table (see ColumnBands), between +left+ and +right+ (PDF points).
    #
    # - <tt>key</tt>: the header label as written in the profile (matched case-insensitively and ignoring spaces), with a
    #   '#n' suffix for its n-th occurrence in the same header ('POS', 'POS#2'); for a lap band, the label as printed
    #   ('100 m');
    # - <tt>field</tt>: Symbol from the profile (:lap for a lap band);
    # - <tt>align</tt>: :left | :right | nil (both edges equally stable, or no data to tell);
    # - <tt>lap_length</tt>: Integer (metres) for a lap band, else nil.
    #
    Band = Data.define(:key, :field, :left, :right, :align, :lap_length)

    # (Reopened to add the helpers.)
    class Band
      def width = right - left
      def lap? = !lap_length.nil?
      def text? = align == :left

      # Distance of +word+ from the band edge its alignment makes significant (both edges when the alignment is unknown).
      def edge_distance(word)
        case align
        when :left then (word.left - left).abs
        when :right then (word.right - right).abs
        else [(word.left - left).abs, (word.right - right).abs].min
        end
      end

      def to_s = "#{key}(#{field}) #{left.round(1)}-#{right.round(1)} #{align}"
    end
  end
end
