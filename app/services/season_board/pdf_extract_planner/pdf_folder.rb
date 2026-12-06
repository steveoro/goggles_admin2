# frozen_string_literal: true

module SeasonBoard
  class PdfExtractPlanner
    #
    # = SeasonBoard::PdfExtractPlanner::PdfFolder
    #
    # The result PDFs of one season ('pdfs/<season>/*.pdf' of the data folder: the files of the Sources PDFs tab, each
    # resolved through Sources::FileGuard and PdfResults::ScanRunner.scannable?, as the PDF page does) and the file
    # rules of an automatic extraction (P11b), cheap checks on the files and the PDF state only:
    #
    # 1. :lt4_exists     its '<base>-lt4.json' is in 'results.new/<season>' or 'results.done/<season>' (never forced);
    # 2. :legacy_output  the legacy scan wrote its '<base>.json' there (a results source of the same PDF);
    # 3. :duplicate      the download ledger ('pdfs/<season>/downloads.json', Sources::Cleanup::PdfLedger) lists its
    #                    name as an alias of another file;
    # 4. :pending        a scan or extraction of it is queued or running (PdfResults::ScanState);
    # 5. :settled        an extraction of the same file (size and mtime recorded at its start; none recorded: counted
    #                    as the same) ended (ok, exists, no_profile, failed) or was left stale: never retried
    #                    automatically (the operator can still click). A refused automatic run (switch off, DB
    #                    restore, failed enqueue) is no outcome.
    #
    class PdfFolder
      RESULT_FOLDERS = %w[results.new results.done].freeze

      attr_reader :guard

      def initialize(data_dir:, season_id:)
        @data_dir = Pathname.new(data_dir)
        @season_id = season_id.to_s
        @guard = Sources::FileGuard.new(root: @data_dir)
      end

      # Real paths (Pathname) of the season's result PDFs, oldest file first (mtime, then name).
      def paths
        dir = @data_dir.join(PdfResults::Extraction::PDF_FOLDER, @season_id)
        return [] unless dir.directory?

        dir.glob('*.pdf').filter_map { |path| real_pdf(path) }.uniq.sort_by { |path| [path.mtime, path.basename.to_s] }
      end

      # The file rule the PDF fails (Symbol), or nil. +state+: its PdfResults::ScanState (or nil).
      def reason(path, state)
        if output?(path, '-lt4') then :lt4_exists
        elsif output?(path, '') then :legacy_output
        elsif duplicate?(path) then :duplicate
        elsif state&.pending? then :pending
        elsif settled?(path, state) then :settled
        end
      end

      # An extraction of the same file ended or was left stale (see the class notes).
      def self.settled?(path, state)
        return false unless state&.extraction? && !state.refused? && (state.done? || state.failed? || state.stale?)

        state.file.nil? || state.file == PdfResults::ScanState.file_signature(path)
      end

      # Path of the PDF relative to the data folder (for the links of the PDF page).
      delegate :relative, to: :guard

      private

      def real_pdf(path)
        return if path.basename.to_s.start_with?('.')

        real = guard.resolve!(path)
        real if PdfResults::ScanRunner.scannable?(real, root: guard.root)
      rescue Sources::FileGuard::Refused
        nil
      end

      # '<base><suffix>.json' of the PDF exists in 'results.new/<season>' or 'results.done/<season>'.
      def output?(path, suffix)
        name = "#{path.basename('.*')}#{suffix}.json"
        RESULT_FOLDERS.any? { |folder| @data_dir.join(folder, @season_id, name).file? }
      end

      # The ledger lists the name as an alias of another file (aliases read once).
      def duplicate?(path)
        @aliases ||= begin
          files = Sources::Cleanup::PdfLedger.new(path.dirname).read&.fetch('files') || {}
          files.values.grep(Hash).flat_map { |entry| Array(entry['aliases']) }.to_set - files.keys
        end
        @aliases.include?(path.basename.to_s)
      end

      def settled?(path, state) = self.class.settled?(path, state)
    end
  end
end
