# frozen_string_literal: true

require 'tmpdir'

module PdfResults
  module Regress
    #
    # = PdfResults::Regress::Runner
    #
    # Reads the result PDFs of a season with the current code: every '*.pdf' (or '.PDF') of 'pdfs/<season>/' and of the
    # archive 'pdfs.done/<season>/', by file name (the key of a PDF in the baseline, so a PDF archived after the
    # baseline keeps its key; a name present in both folders is read once, from 'pdfs/', and noted). Each PDF is
    # extracted into its own temporary folder (PdfResults::Extraction with +season_id+ and +output_dir+), removed
    # right after: nothing is written under the data root.
    #
    # == Usage
    #   runner = PdfResults::Regress::Runner.new(seasons: [242, 252], only: 'Buonconsiglio')
    #   runner.summaries(242) { |name, summary| puts name } # => { file name => Regress::Summary hash }
    #   runner.notes # => ['242: x.pdf is in pdfs/ and pdfs.done/: read from pdfs/']
    #
    class Runner
      FOLDERS = [Extraction::PDF_FOLDER, ExtractionPaths::ARCHIVE_PDF_FOLDER].freeze

      attr_reader :seasons, :data_root

      # - seasons: season ids; only: read only the PDFs whose file name contains this text.
      def initialize(seasons:, data_root: Rails.root.join('crawler/data'), only: nil)
        @seasons = Array(seasons).map(&:to_i)
        @data_root = Pathname.new(data_root)
        @only = only.presence
        @notes = []
      end

      def notes = @notes.uniq

      # The PDFs of +season_id+ to read, by file name (Pathnames).
      def pdfs(season_id)
        found = FOLDERS.flat_map do |folder|
          Dir.glob(@data_root.join(folder, season_id.to_s, '*.{pdf,PDF}').to_s).map { |path| Pathname.new(path) }
        end
        found.group_by(&:basename).sort_by { |name, _paths| name.to_s }.filter_map do |name, paths|
          next unless wanted?(name)

          note_duplicate(season_id, name) if paths.size > 1
          paths.first
        end
      end

      # { file name => summary } of +season_id+, yielding each one as it is read.
      def summaries(season_id)
        pdfs(season_id).to_h do |pdf|
          summary = Dir.mktmpdir('pdf_regress') do |dir|
            Summary.call(Extraction.call(pdf_path: pdf.to_s, data_root: @data_root, output_dir: dir, season_id:), data_root: @data_root)
          end
          yield(pdf.basename.to_s, summary) if block_given?
          [pdf.basename.to_s, summary]
        end
      end

      private

      def wanted?(name) = @only.nil? || name.to_s.include?(@only)

      def note_duplicate(season_id, name)
        @notes << "#{season_id}: #{name} is in #{FOLDERS.first}/ and #{FOLDERS.last}/: read from #{FOLDERS.first}/"
      end
    end
  end
end
