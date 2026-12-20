# frozen_string_literal: true

module PdfResults
  module Regress
    #
    # = PdfResults::Regress::Formatter
    #
    # The console text of pdf_results:regress: one progress line per PDF read, one line per season, one block per PDF
    # that is not unchanged (Regress::Diff::Result).
    #
    module Formatter
      ARROW = '→'
      ROW_FIELDS = %w[event gender category rank name year team timing status].freeze
      PAIR_FIELDS = %w[event gender category name year].freeze
      # Statuses that are no failure of the extraction (read, or no layout profile matches).
      READ_OR_UNMATCHED = %w[ok no_profile].freeze

      module_function

      # "[3/120] x.pdf: ok fin v4, 545 results" / "[4/120] y.pdf: no_profile - <message>"
      def progress_line(index, total, name, summary)
        state = if summary['status'] == 'ok'
                  "ok #{summary['profile']} v#{summary['profile_version']}, #{summary.dig('counts', 'results')} results"
                else
                  "#{summary['status']} - #{summary['message']}"
                end
        "[#{index}/#{total}] #{name}: #{state}"
      end

      # +results+: { file name => Diff::Result } (gone ones included); +current+: { file name => summary } of the PDFs
      # read now ("not read": no profile matches, or the extraction failed, e.g. a damaged PDF).
      def season_line(season_id, results, current)
        kinds = results.values.map(&:kind).tally
        statuses = current.values.pluck('status')
        failed = statuses.count { |status| READ_OR_UNMATCHED.exclude?(status) }
        "Season #{season_id}: #{current.size} PDFs - #{kinds[:unchanged].to_i} unchanged, #{kinds[:changed].to_i} changed, " \
          "#{kinds[:new].to_i} new, #{kinds[:gone].to_i} gone; not read: #{statuses.count('no_profile')} no profile, #{failed} failed"
      end

      # The block of one PDF; +limit+: rows printed per list (nil: every one).
      def pdf_block(name, result, limit:)
        return new_line(name, result) if result.kind == :new
        return "#{name} (gone): #{result.removed.size} rows" if result.kind == :gone

        [*header_lines(name, result), *changed_lines(result, limit), *row_lines('removed', result.removed, limit),
         *row_lines('added', result.added, limit)].join("\n")
      end

      # "x.pdf (new): 120 rows", or its status and message when it was not read ("x.pdf (new): failed - damaged").
      def new_line(name, result)
        status, message = result.header.values_at('status', 'message').map { |pair| pair&.last }
        return "#{name} (new): #{status} - #{message}" if status && status != 'ok'

        "#{name} (new): #{result.added.size} rows"
      end

      def header_lines(name, result)
        lines = ["#{name} (#{result.kind})#{": #{pairs_text(result.header)}" if result.header.any?}"]
        lines << "  flags: #{pairs_text(result.flags, ', ')}" if result.flags.any?
        lines << "  counts: #{pairs_text(result.counts, ', ')}" if result.counts.any?
        lines
      end

      def changed_lines(result, limit)
        result.changed.flat_map do |fields, pairs|
          ["  changed #{fields} (#{pairs.size}):", *limited(pairs, limit) { |(old_row, new_row)| "    #{pair_text(old_row, new_row)}" }]
        end
      end

      def row_lines(label, rows, limit)
        return [] if rows.empty?

        ["  #{label} (#{rows.size}):", *limited(rows, limit) { |row| "    #{row_text(row)}" }]
      end

      def pairs_text(changes, separator = '; ')
        changes.map { |key, (old, new)| change_text(key, old, new) }.join(separator)
      end

      def pair_text(old_row, new_row)
        fields = Summary::ROW_KEYS.reject { |field| old_row[field] == new_row[field] }
        changes = fields.map { |field| change_text(field, old_row[field], new_row[field]) }
        "#{old_row.values_at(*PAIR_FIELDS).compact.join(' ')}: #{changes.join('; ')}"
      end

      # "team Team A → Team B" (a missing value printed as '-')
      def change_text(key, old, new) = "#{key} #{old.nil? ? '-' : old} #{ARROW} #{new.nil? ? '-' : new}"

      def row_text(row) = row.values_at(*ROW_FIELDS).compact.join(' ')

      def limited(items, limit, &)
        shown = limit ? items.first(limit) : items
        lines = shown.map(&)
        lines << "    … #{items.size - shown.size} more" if shown.size < items.size
        lines
      end
    end
  end
end
