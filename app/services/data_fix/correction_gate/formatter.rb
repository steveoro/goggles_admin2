# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Formatter
    #
    # The text of a Result for the console (rake pdf_results:gate): the verdict, the expected outcome, then each check
    # (PASS / FAIL) with its offending rows (at most Problem::MAX_ROWS each). English only, like the other rake
    # reports.
    #
    module Formatter
      KINDS = { 'individual' => 'Individual results', 'relays' => 'Relays' }.freeze
      KIND_COUNTS = %w[updated changed moved created deleted untouched laps_added relay_swimmers_added relay_laps_added].freeze

      module_function

      def call(result)
        lines = ["Gate: #{result.status.upcase.tr('_', ' ')}#{" (#{result.reason})" if result.reason}", "Meeting: #{result.meeting_id || '-'}"]
        return lines.join("\n") unless result.applicable?

        lines.concat(outcome_lines(result.outcome))
        lines.push('', 'Checks:')
        result.checks.each { |check| lines.concat(check_lines(check)) }
        lines.join("\n")
      end

      def outcome_lines(outcome)
        return [] if outcome.blank?

        lines = ['', 'Expected outcome:']
        KINDS.each { |key, label| lines.concat(kind_lines(label, outcome[key].to_h)) }
        lines << "  New entities: #{pairs_text(outcome['entities'])}"
      end

      def kind_lines(label, counts)
        lines = ["  #{label}: #{KIND_COUNTS.filter_map { |name| "#{name.tr('_', ' ')} #{counts[name]}" if counts.key?(name) }.join(', ')}"]
        lines << "    changed by field: #{pairs_text(counts['by_field'])}" if counts['by_field'].present?
        lines << "    moved by: #{pairs_text(counts['moved_by'])}" if counts['moved_by'].present?
        lines << "    deleted ids: #{Array(counts['deleted_ids']).join(', ')}" if counts['deleted_ids'].present?
        lines
      end

      def check_lines(check)
        head = "  #{check['passed'] ? 'PASS' : 'FAIL'} #{check['key']}#{" (#{check['count']})" unless check['passed']}"
        [head] + Array(check['rows']).map { |row| "      #{row_text(row)}" }
      end

      def row_text(row)
        who = [row['event'], row['gender'], row['category']].compact.join(' ')
        times = "source #{row['source_time'] || '-'} / DB #{row['db_time'] || '-'}"
        [row['problem'], ("id #{row['id']}" if row['id']), who.presence, row['name'], times, row['import_key'], row['detail']].compact.join(' | ')
      end

      def pairs_text(hash) = hash.to_h.map { |key, value| "#{key.to_s.tr('_', ' ')} #{value}" }.join(', ')
    end
  end
end
