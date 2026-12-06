# frozen_string_literal: true

module Sources
  class Index
    #
    # = Sources::Index::Pdfs
    #
    # Rows of the PDFs tab: the PDFs in 'pdfs/<season>', with their TXT (pdftotext output), their JSON (the LT2
    # source a full scan writes in 'results.new/<season>/<base>.json') and the state of their last scan
    # (Ops::Snapshot 'pdf_scan:<sha1>', see PdfScanJob; PdfExtractJob shares it: an LT4 badge when the extraction's
    # file is there, "needs a profile" when its last outcome was no_profile). The primary action opens the PDF page
    # (preview, extraction report, legacy scan form and scan result).
    #
    class Pdfs
      def initialize(index)
        @index = index
      end

      def rows
        @index.files_in('pdfs', '*.pdf').map do |path|
          @index.file_row(path, badges: badges(path), primary: open_action(path))
        end
      end

      private

      def badges(path)
        txt = path.sub_ext('.txt')
        json = @index.season_dir('results.new').join(path.basename.sub_ext('.json'))
        [
          (Badge.new(label: 'TXT', tone: 'secondary', title: I18n.t('sources.pdfs.badges.txt')) if txt.file?),
          (Badge.new(label: 'JSON', tone: 'success', title: I18n.t('sources.pdfs.badges.json')) if json.file?),
          lt4_badge(path),
          scan_badge(path)
        ].compact
      end

      # The LT4 written by the profile engine ('results.new/<season>/<base>-lt4.json').
      def lt4_badge(path)
        return unless @index.season_dir('results.new').join("#{path.basename('.*')}-lt4.json").file?

        Badge.new(label: 'LT4', tone: 'success', title: I18n.t('sources.pdfs.badges.lt4'))
      end

      # The last scan or extraction (an extraction that wrote the LT4 is shown by the LT4 badge alone).
      def scan_badge(path)
        scan = PdfResults::ScanState.read(path)
        return if scan.nil? || (scan.extraction? && scan.done? && scan.outcome.in?(%w[ok exists]))

        Badge.new(label: scan.short_label, tone: scan.tone, title: scan.label)
      end

      def open_action(path)
        RowAction.new(label: I18n.t('sources.pdfs.actions.open'), icon: 'fa-magnifying-glass',
                      path: @index.url_helpers.sources_pdf_path(path: @index.relative(path)))
      end
    end
  end
end
