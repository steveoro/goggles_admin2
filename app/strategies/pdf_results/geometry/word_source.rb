# frozen_string_literal: true

require 'open3'

module PdfResults
  module Geometry
    #
    # = PdfResults::Geometry::WordSource
    #
    # The words of a PDF, page by page, with their coordinates, read from `pdftotext -tsv` (poppler; no shell, the
    # output is piped and never cached on disk).
    #
    # TSV rules: each row is split on tab with a limit of 12 (the text is the last column and is kept verbatim: no CSV
    # parser, since words such as `"DBMEETING"` carry literal quotes); only level-5 rows are words (the `###PAGE###`,
    # `###FLOW###` and `###LINE###` marker rows are skipped); every page announced by a level-1 row gets an entry, so a
    # blank page gives an empty array.
    #
    # Rotated text is dropped: a TSV text line (the words sharing page, block, paragraph and line numbers) whose union
    # box is drawn vertically (Word.rotated_box?: more than 1.8 times taller than wide, at least 3 characters) goes away
    # with all its words, short ones included (Niagara's margin "Generato da NIAGARA by Siteland" also has 'da' and 'by',
    # which are not taller than wide). Narrow upright tokens (ranks '1', '-', 'Il') never qualify.
    #
    module WordSource
      # Raised when the PDF is missing, or pdftotext is missing or fails.
      class Error < StandardError; end

      COMMAND = 'pdftotext'
      COLUMNS = 12
      MARKER = /\A###(?:PAGE|FLOW|LINE)###\z/

      module_function

      # Runs pdftotext on +pdf_path+ (optionally on a page range) and returns one Array of Words per page.
      def call(pdf_path, first_page: nil, last_page: nil)
        path = File.expand_path(pdf_path.to_s) # absolute: a name starting with '-' is never taken for an option
        raise Error, "PDF not found: #{path}" unless File.file?(path)

        stdout, stderr, status = Open3.capture3(*command(path, first_page, last_page))
        raise Error, "#{COMMAND} failed (exit #{status.exitstatus}) on #{path}: #{stderr.strip}" unless status.success?

        parse_tsv(stdout)
      rescue Errno::ENOENT, Errno::EACCES => e
        raise Error, "#{COMMAND} is not available (install poppler-utils): #{e.message}"
      end

      # Same result as #call, from the TSV text itself (fixtures). <tt>keep_rotated: true</tt> keeps the rotated text.
      def parse_tsv(string, keep_rotated: false)
        pages = {}
        tsv_lines = Hash.new { |hash, key| hash[key] = [] }
        each_row(string) do |row|
          pages[row[1].to_i] ||= [] # every page announced gets an entry, a blank one too
          tsv_lines[row[1..4]] << build_word(row) if word_row?(row)
        end
        tsv_lines.each_value do |words|
          pages[words.first.page].concat(words) if keep_rotated || !rotated_line?(words)
        end
        pages.sort.map(&:last)
      end

      def command(path, first_page, last_page)
        args = [COMMAND, '-tsv']
        args += ['-f', Integer(first_page).to_s] if first_page
        args += ['-l', Integer(last_page).to_s] if last_page
        args + [path, '-']
      end

      def each_row(string)
        text = string.to_s.dup.force_encoding(Encoding::UTF_8).scrub
        text.each_line(chomp: true) do |raw|
          row = raw.delete_suffix("\r").split("\t", COLUMNS)
          yield row if row.size == COLUMNS && row[0].match?(/\A\d+\z/)
        end
      end

      def word_row?(row) = row[0] == '5' && !MARKER.match?(row[11]) && !row[11].strip.empty?

      def build_word(row)
        Word.new(page: row[1].to_i, left: row[6].to_f, top: row[7].to_f, width: row[8].to_f, height: row[9].to_f, text: row[11])
      end

      # True when the union box of the words of one TSV line is drawn vertically.
      def rotated_line?(words)
        left = words.map(&:left).min
        top = words.map(&:top).min
        width = words.map(&:right).max - left
        height = words.map(&:bottom).max - top
        Word.rotated_box?(width, height, words.sum { |word| word.text.strip.length })
      end

      private_class_method :command, :each_row, :word_row?, :build_word, :rotated_line?
    end
  end
end
