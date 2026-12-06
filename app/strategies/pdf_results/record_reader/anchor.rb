# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::Anchor
    #
    # Tells the lines that start a record (used by PageWalker): a line of two words or more with a value of the right
    # type in the band of one of the profile's +record.anchor+ fields (a rank, a status or '-' in the rank band: FICR
    # prints NP there, Niagara '-'; a lane in the lane band: the NON CLASSIFICATI rows of a FIN heat sheet have only the
    # lane), or whose first word overlaps no band, lies left of the first text band and is such a value (the FIN
    # riepilogo prints the lane of an unranked row where its header has no column).
    #
    class Anchor
      def initialize(bands, profile, context)
        @bands = bands
        @profile = profile
        @context = context
      end

      def anchor?(line)
        return false if line.words.size < 2

        cells = @bands.assign(line)
        banded?(cells) || loose?(line.words.first)
      end

      # The anchor field a leading word (see #loose?) holds: the lane in an unranked section, else the first anchor
      # field accepting it.
      def self.leading_field(profile, context, text)
        fields = profile.anchor_fields
        fields = [:lane] + fields if context.unranked && fields.include?(:lane)
        fields.find { |field| FieldTypes.accepts?(field, text) }
      end

      private

      def banded?(cells)
        @profile.anchor_fields.any? do |field|
          @bands.bands.any? do |band|
            words = band.field == field ? cells[band] : []
            words.any? && (FieldTypes.accepts?(field, words.map(&:text).join(' ')) || FieldTypes.accepts?(field, words.first.text))
          end
        end
      end

      def loose?(word)
        return false if @bands.band_for(word)

        text_band = @bands.bands.find { |band| FieldTypes.text?(band.field) }
        text_band && word.right <= text_band.left && !self.class.leading_field(@profile, @context, word.text).nil?
      end
    end
  end
end
