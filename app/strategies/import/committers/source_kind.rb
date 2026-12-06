# frozen_string_literal: true

module Import
  module Committers
    #
    # = SourceKind
    #
    # What kind of source file a commit reads, for the update rules that depend on it (ResultUpdateRules): a PDF
    # extraction (PdfResults::Extraction) writes '_meta.source' == 'pdf_profile' in its LT4 file; a crawler file has
    # no such stamp.
    #
    # @author Steve A.
    #
    module SourceKind
      PDF_PROFILE = 'pdf_profile'

      module_function

      # True when the source file at +path+ is a PDF extraction; false for any other file, a missing or unreadable one.
      def pdf_profile?(path)
        return false if path.blank? || !File.file?(path)

        payload = JSON.parse(File.read(path))
        payload.is_a?(Hash) && payload['_meta'].is_a?(Hash) && payload['_meta']['source'] == PDF_PROFILE
      rescue JSON::ParserError, SystemCallError
        false
      end
    end
  end
end
