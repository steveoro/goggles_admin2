# frozen_string_literal: true

require 'fileutils'

module Sources
  module Cleanup
    #
    # = Sources::Cleanup::PdfLedger
    #
    # The Ruby side of the crawler's download ledger 'pdfs/<season>/downloads.json' (crawler/server/pdf-ledger.js):
    # { "version": 1, "files": { "<file>.pdf": { "sha256", "url", "meetingURL", "meetingName", "downloadedAt",
    # "aliases": [] } } }.
    #
    # The clean-up reads it (#main_names: the names the crawler recorded as the main file of a download) and, once a
    # duplicate PDF has been moved away, records its name as an alias of the copy kept (#alias!), so the ledger keeps
    # saying where the content is. A missing or unreadable ledger is left alone (the crawler rebuilds its entries
    # lazily and keeps a corrupt file as 'downloads.json.bad'); the write is atomic (temp + rename).
    #
    class PdfLedger
      FILENAME = 'downloads.json'

      # - dir: the 'pdfs/<season>' folder.
      def initialize(dir)
        @path = Pathname.new(dir).join(FILENAME)
      end

      # The parsed ledger (Hash with a 'files' Hash), or nil when missing, unreadable or of another shape.
      def read
        data = JSON.parse(@path.read)
        data.is_a?(Hash) && data['files'].is_a?(Hash) ? data : nil
      rescue JSON::ParserError, SystemCallError
        nil
      end

      # Names of the ledger entries (the main files), [] without a readable ledger.
      def main_names = read&.fetch('files')&.keys.to_a

      # Records +moved+ (a file name) as an alias of +kept+: the entry of +moved+, if any, is folded into the one of
      # +kept+ (created from it when +kept+ has none). True when the ledger changed.
      def alias!(kept:, moved:)
        data = read
        return false unless data

        files = data['files']
        entry = files[kept] || files.delete(moved)
        return false unless entry.is_a?(Hash)

        old = files.delete(moved)
        names = Array(entry['aliases']) + (old ? Array(old['aliases']) : []) + [moved]
        entry['aliases'] = names.uniq - [kept]
        files[kept] = entry
        write!(data)
        true
      rescue SystemCallError => e
        Rails.logger.warn("[Sources::Cleanup::PdfLedger] #{@path}: #{e.class}: #{e.message}")
        false
      end

      private

      def write!(data)
        tmp = Pathname.new("#{@path}.tmp-#{Process.pid}")
        tmp.write("#{JSON.pretty_generate(data)}\n")
        File.rename(tmp, @path)
      end
    end
  end
end
