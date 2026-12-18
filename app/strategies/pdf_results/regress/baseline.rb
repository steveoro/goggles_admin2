# frozen_string_literal: true

require 'version'

module PdfResults
  module Regress
    #
    # = PdfResults::Regress::Baseline
    #
    # The stored summaries of pdf_results:regress, one JSON file per season ('tmp/pdf_regress/<season>.json', never
    # under crawler/data):
    #
    #   { 'saved_at' => ISO 8601, 'version' => Version::SEMANTIC, 'pdfs' => { file name => Regress::Summary hash } }
    #
    # Compact JSON (three seasons take tens of MB). Written atomically (a temporary file in the same folder, then
    # renamed): an interrupted save leaves the previous baseline as it was.
    #
    class Baseline
      DEFAULT_ROOT = 'tmp/pdf_regress'

      def initialize(root: Rails.root.join(DEFAULT_ROOT))
        @root = Pathname.new(root)
      end

      def path(season_id) = @root.join("#{season_id}.json")

      def exist?(season_id) = path(season_id).file?

      def read(season_id) = JSON.parse(File.read(path(season_id)))

      # +pdfs+: { file name => summary }
      def write(season_id, pdfs)
        FileUtils.mkdir_p(@root)
        target = path(season_id)
        temp = @root.join(".#{target.basename}.#{Process.pid}.tmp")
        File.write(temp, JSON.generate('saved_at' => Time.now.utc.iso8601, 'version' => Version::SEMANTIC, 'pdfs' => pdfs))
        File.rename(temp, target)
        target
      ensure
        FileUtils.rm_f(temp) if temp
      end
    end
  end
end
