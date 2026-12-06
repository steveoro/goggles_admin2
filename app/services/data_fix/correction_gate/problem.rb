# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Problem
    #
    # The plain data of the checks (string keys, ready for JSON and the ops cache):
    # - .check(key, problems): { 'key', 'passed', 'count', 'rows' (the first MAX_ROWS problems) };
    # - .row(problem, ...): one offending row { 'problem' (i18n key data_fix_gate.gate.problems.<problem>), 'id' (MIR /
    #   MRR id, or nil), 'import_key', 'name', 'event', 'category', 'gender', 'source_time' (the printed or staged
    #   time), 'db_time', 'detail' } (blank values left out).
    #
    module Problem
      MAX_ROWS = 20

      module_function

      def check(key, problems)
        { 'key' => key.to_s, 'passed' => problems.empty?, 'count' => problems.size, 'rows' => problems.first(MAX_ROWS) }
      end

      # +sources+: +pair:+ (a report pair or report row, symbol keys), +staged:+ (a Staged row), +db_row:+ (a DbIndex
      # entry); the first one holding a value gives it.
      def row(problem, id: nil, detail: nil, **sources)
        pair = sources[:pair] || {}
        staged = sources[:staged] || {}
        identity = %i[event category gender].to_h { |key| [key.to_s, pair[key] || staged[key] || sources[:db_row]&.dig(key)] }
        { 'problem' => problem.to_s, 'id' => id, 'import_key' => staged[:import_key], 'name' => name_of(pair, staged), **identity,
          'source_time' => pair[:time] || time(staged[:time]), 'db_time' => db_time(pair, sources[:db_row]), 'detail' => detail.presence }
          .compact_blank
      end

      def name_of(pair, staged)
        name = pair[:name] || pair[:relay_name] || pair[:team]
        return [name, pair[:year]].compact.join(' ') if name

        staged[:swimmer_key].presence || staged[:team_key]
      end

      def db_time(pair, db_row) = db_row ? time(db_row[:time]) : pair.dig(:db, :time)

      def time(hundredths) = PdfResults::Lt4Writer::Laps.format_hundredths(hundredths)
    end
  end
end
