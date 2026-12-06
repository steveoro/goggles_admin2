# frozen_string_literal: true

module DataFix
  module PostCommitChecks
    #
    # = DataFix::PostCommitChecks::ResultHealth
    #
    # The Health::ResultChecks (cross-program duplicates, relays without swimmers, empty programs, ranks) of a season
    # or of one committed meeting, as the report section of the post-commit checks. Read-only.
    #
    # Report: { status:, checks: { 'results.ranks' => { status:, label:, meetings_count:, total:, meetings: [...] } } }
    # - the check status is the worst severity of its rows: 'error', 'warning' or 'ok' (an 'info' row, e.g. an empty
    #   program, never turns the report into a warning);
    # - each meeting entry: { meeting_id:, meeting_description:, count:, severity:, payload: } (the Health finding
    #   payload, String keys); the label is the i18n text of the check title.
    #
    module ResultHealth
      module_function

      # == Params:
      # - season_id: the committed season; meeting_id: restricts the checks to the committed meeting (optional).
      def build(season_id, meeting_id: nil)
        checks = Health::ResultChecks.classes.to_h do |key, klass|
          [key, check_report(key, klass.new(season_id:, meeting_id:).rows)]
        end
        { status: worst_status(checks.values), checks: }
      end

      def check_report(key, rows)
        { status: row_status(rows), label: I18n.t("health.checks.#{key}.title"), meetings_count: rows.size,
          total: rows.sum(&:count), meetings: rows.map { |row| meeting_entry(row) } }
      end

      def meeting_entry(row)
        { meeting_id: row.meeting_id, meeting_description: row.description, count: row.count, severity: row.severity,
          payload: row.payload }
      end

      # 'error' or 'warning' for the worst row, else 'ok'.
      def row_status(rows)
        severities = rows.map(&:severity)
        return 'error' if severities.include?('error')

        severities.include?('warning') ? 'warning' : 'ok'
      end

      def worst_status(reports)
        statuses = reports.pluck(:status)
        return 'error' if statuses.include?('error')

        statuses.include?('warning') ? 'warning' : 'ok'
      end
    end
  end
end
