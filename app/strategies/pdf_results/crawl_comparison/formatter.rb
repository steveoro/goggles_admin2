# frozen_string_literal: true

module PdfResults
  class CrawlComparison
    #
    # = PdfResults::CrawlComparison::Formatter
    #
    # The text of a CrawlComparison::Report for the console (rake pdf_results:compare_crawl), in the compare_db style
    # (DbComparison::Formatter tables): the rows and fields tables, the notes, the differences grouped by field, the rows
    # only in the PDF / only in the crawl, each list cut to its first +limit+ rows (nil: all).
    #
    module Formatter
      ROW_COLUMNS = { pdf: 'PDF', crawl: 'Crawl', paired: 'Paired', only_pdf: 'Only PDF', only_crawl: 'Only crawl' }.freeze
      FIELD_COLUMNS = { compared: 'Compared', equal: 'Equal', different: 'Different', pdf_empty: 'PDF empty', crawl_empty: 'Crawl empty' }.freeze

      module_function

      def call(report, limit: 30)
        lines = ['', tables.table('Rows', ROW_COLUMNS, report.rows), '', tables.table('Field', FIELD_COLUMNS, report.fields)]
        lines.push('', 'Notes:', *report.notes.map { |note| "  - #{note}" }) if report.notes.any?
        lines.concat(difference_lines(report.differences, limit))
        lines.concat(list_lines('Only in the PDF', report.only_pdf, limit))
        lines.concat(list_lines('Only in the crawl', report.only_crawl, limit))
        lines.join("\n")
      end

      def tables = DbComparison::Formatter

      def difference_lines(differences, limit)
        lines = ['', "Differences: #{differences.size}"]
        differences.group_by { |diff| diff[:field] }.each do |field, list|
          lines << "#{field}: #{list.size}#{tables.cut_note(list, limit)}"
          lines.concat(tables.first(list, limit).map { |diff| "  #{difference_text(diff)}" })
        end
        lines
      end

      def difference_text(diff)
        values = "PDF #{diff[:pdf].inspect} / crawl #{diff[:crawl].inspect}"
        "#{diff[:who]} | #{[diff[:item], values].compact.join(': ')}"
      end

      def list_lines(title, list, limit)
        ['', "#{title}: #{list.size}#{tables.cut_note(list, limit)}", *tables.first(list, limit).map { |item| "  #{item}" }]
      end
    end
  end
end
