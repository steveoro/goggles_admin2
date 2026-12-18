# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ExtractionPaths
  #
  # The naming convention of PdfResults::Extraction, both ways: the result PDF '<root>/pdfs/<season>/<base>.pdf' is
  # written as the Data-Fix source '<root>/results.new/<season>/<base>-lt4.json'. Used by the extraction itself, by the
  # Sources PDF page (the source of a PDF) and by DataFix::PdfReextractComponent (the PDF of a source). Pure path
  # arithmetic: the files may be missing.
  #
  # == Usage
  #   PdfResults::ExtractionPaths.lt4_path_for('crawler/data/pdfs/262/x-res.pdf')
  #   # => #<Pathname:crawler/data/results.new/262/x-res-lt4.json>
  #   PdfResults::ExtractionPaths.pdf_path_for('crawler/data/results.new/262/x-res-lt4.json')
  #   # => #<Pathname:crawler/data/pdfs/262/x-res.pdf>
  #
  module ExtractionPaths
    LT4_SUFFIX = '-lt4.json'
    SEASON_FOLDER_RE = /\A\d+\z/
    # Where the Files tab Archive (Sources::Archive) moves a result PDF already processed.
    ARCHIVE_PDF_FOLDER = 'pdfs.done'

    module_function

    # The season id of a result PDF '<root>/pdfs/<season>/<file>' or archived '<root>/pdfs.done/<season>/<file>'
    # (Integer; nil elsewhere). For the read-only readers of archived PDFs (pdf_results:regress, compare_db), which pass
    # it to PdfResults::Extraction as +season_id+.
    def pdf_season_id(path)
      pdf = Pathname.new(path)
      (season_folder(pdf, Extraction::PDF_FOLDER) || season_folder(pdf, ARCHIVE_PDF_FOLDER))&.to_i
    end

    # '<root>/pdfs/<season>/<base>.pdf' => '<root>/results.new/<season>/<base>-lt4.json' (Pathname; nil when the PDF is
    # not in a season folder of 'pdfs').
    def lt4_path_for(pdf_path)
      pdf = Pathname.new(pdf_path)
      season = season_folder(pdf, Extraction::PDF_FOLDER)
      return unless season

      pdf.dirname.dirname.dirname.join(Extraction::OUTPUT_FOLDER, season, "#{pdf.basename('.*')}#{LT4_SUFFIX}")
    end

    # The inverse: '<root>/results.new/<season>/<base>-lt4.json' => '<root>/pdfs/<season>/<base>.pdf' (Pathname; the
    # '.PDF' spelling when only that one exists; nil when the source is not named and placed like an extraction output).
    def pdf_path_for(lt4_path)
      lt4 = Pathname.new(lt4_path)
      base = lt4.basename.to_s.delete_suffix(LT4_SUFFIX)
      season = season_folder(lt4, Extraction::OUTPUT_FOLDER)
      return if season.nil? || base.empty? || base == lt4.basename.to_s

      folder = lt4.dirname.dirname.dirname.join(Extraction::PDF_FOLDER, season)
      paths = %w[.pdf .PDF].map { |ext| folder.join("#{base}#{ext}") }
      paths.find(&:file?) || paths.first
    end

    # The season folder name of '<top>/<season>/<file>' when its parent is +top+ and is numeric, else nil.
    def season_folder(path, top)
      folder = path.dirname
      return unless folder.dirname.basename.to_s == top && folder.basename.to_s.match?(SEASON_FOLDER_RE)

      folder.basename.to_s
    end
  end
end
