# frozen_string_literal: true

module PdfResults
  class DbComparison
    #
    # = PdfResults::DbComparison::Formatter
    #
    # The text of a Report for the console (rake pdf_results:compare_db): the meeting check, the summary tables,
    # the notes, then the differences grouped by field and the rows only in the PDF / only in the DB, each list cut
    # to its first +limit+ rows (nil: all).
    #
    module Formatter
      PAIR_COLUMNS = { pdf: 'PDF', db: 'DB', paired: 'Paired', paired_by_time: 'By time', paired_by_name_prefix: 'By prefix',
                       only_pdf: 'Only PDF', only_db: 'Only DB' }.freeze
      FIELD_COLUMNS = { compared: 'Compared', equal: 'Equal', different: 'Different', not_compared: 'Not compared' }.freeze
      ITEM_COLUMNS = { compared: 'Compared', equal: 'Equal', different: 'Different', only_pdf: 'Only PDF', only_db: 'Only DB' }.freeze

      module_function

      def call(report, limit: 30)
        lines = meeting_lines(report.meeting) + summary_lines(report.summary)
        lines.push('', 'Notes:', *report.notes.map { |note| "  - #{note}" }) if report.notes.any?
        lines.concat(difference_lines(report.differences, limit))
        lines.concat(rows_lines('Only in the PDF', report.only_in_pdf, limit))
        lines.concat(rows_lines('Only in the DB', report.only_in_db, limit))
        lines.join("\n")
      end

      def summary_lines(summary)
        [
          '', table('Rows', PAIR_COLUMNS, 'Individual results' => summary[:individual], 'Relays' => summary[:relays]),
          '', table('Field', FIELD_COLUMNS, summary[:fields]), '', table('Items', ITEM_COLUMNS, summary[:items])
        ]
      end

      def meeting_lines(meeting)
        [
          "Meeting: #{meeting[:id]} #{meeting[:description].inspect} #{meeting[:date]} (calendar FIN id #{meeting[:results_code] || '-'})",
          "LT4:     #{meeting[:lt4_name].inspect} #{meeting[:lt4_date]} (FIN id #{meeting[:lt4_fin_id] || '-'}) - check: #{meeting[:check]}"
        ]
      end

      # A table: one row per entry of +rows+ ({ label => { column key => value } }).
      def table(title, columns, rows)
        width = [title.size, *rows.keys.map { |label| label.to_s.size }].max + 2
        lines = [[title, columns.values]] + rows.map { |label, stat| [label, stat.values_at(*columns.keys)] }
        lines.map { |label, values| label.to_s.ljust(width) + cells(values, columns.values) }.join("\n")
      end

      # The +values+ right-aligned under the column +names+.
      def cells(values, names)
        values.zip(names).map { |value, name| value.to_s.rjust(name.size.clamp(9, 13)) }.join(' ')
      end

      def difference_lines(differences, limit)
        notes = differences.count { |diff| diff[:kind] == 'note' }
        lines = ['', "Differences: #{differences.size} (#{differences.size - notes} differences, #{notes} notes)"]
        differences.group_by { |diff| diff[:field] }.each do |field, list|
          lines << "#{field}: #{list.size}#{cut_note(list, limit)}"
          lines.concat(first(list, limit).map { |diff| "  #{difference_text(diff)}" })
        end
        lines
      end

      def rows_lines(title, rows, limit)
        ['', "#{title}: #{rows.size}#{cut_note(rows, limit)}", *first(rows, limit).map { |row| "  #{row_text(row)}" }]
      end

      def difference_text(diff)
        values = diff[:details] ? details_text(diff) : "PDF #{diff[:pdf].inspect} / DB #{diff[:db].inspect}"
        parts = [who(diff, diff[:category_pdf], diff[:category_db]), values]
        parts << [diff[:kind], diff[:hint]].compact.join(': ') if diff[:hint] || diff[:kind] == 'note'
        parts << 'paired by time' if diff[:paired_by]
        parts << ids(diff)
        parts.compact.join(' | ')
      end

      def details_text(diff)
        diff[:details].map do |item|
          key = item[:distance] ? "#{item[:distance]}m" : "leg #{item[:order]}"
          ids = item.slice(:lap_id, :mrs_id).map { |name, id| "#{name.to_s.delete_suffix('_id')} #{id}" }.join
          "#{key}: PDF #{item[:pdf] || '-'} / DB #{item[:db] || '-'}#{" (#{ids})" if ids.present?}"
        end.join('; ')
      end

      def row_text(row)
        outcome = [row[:time] || 'no time', ("rank #{row[:rank]}" if row[:rank]), ('DSQ' if row[:dsq]), ('out of race' if row[:out_of_race])]
        [who(row, row[:category], nil), outcome.compact.join(' '), ids(row)].compact.join(' | ')
      end

      def who(item, category, db_category)
        cat = db_category && db_category != category ? "#{category || '-'}/#{db_category}" : (category || db_category)
        name = item[:type] == 'relay' ? "relay #{item[:relay_name] || item[:team]}" : "#{item[:name]} #{item[:year]}"
        "#{[item[:event], item[:gender], cat].compact.join(' ')} | #{name.strip} | #{item[:team] || '-'}"
      end

      def ids(item)
        list = item.slice(:mir_id, :mrr_id, :db_team_id, :program_id).map { |key, id| "#{key.to_s.delete_suffix('_id').tr('_', ' ')} #{id}" }
        list.join(', ').presence
      end

      def first(list, limit) = limit ? list.first(limit) : list

      def cut_note(list, limit) = limit && list.size > limit ? " (first #{limit})" : ''
    end
  end
end
