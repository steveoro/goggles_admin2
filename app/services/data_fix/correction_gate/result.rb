# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Result
    #
    # The outcome of the gate (plain data, string keys inside, so that #to_h / .from_h round-trip through JSON):
    #
    # - +status+: 'pass' | 'fail' | 'not_applicable';
    # - +reason+: why the gate does not apply (NOT_APPLICABLE), or the error that stopped it ('error: ...'), else nil;
    # - +meeting_id+;
    # - +checks+: [{ 'key', 'passed', 'count', 'rows' }] (Problem.check), in the order of CorrectionGate::CHECKS;
    # - +outcome+: the expected outcome (Outcome.build), {} when not applicable;
    # - +computed_at+: ISO 8601.
    #
    Result = Data.define(:status, :reason, :meeting_id, :checks, :outcome, :computed_at) do
      def self.build(checks:, outcome:, meeting_id:)
        new(status: checks.all? { |check| check['passed'] } ? 'pass' : 'fail', reason: nil, meeting_id:, checks:, outcome:,
            computed_at: Time.current.utc.iso8601)
      end

      def self.not_applicable(reason, meeting_id: nil)
        new(status: 'not_applicable', reason: reason.to_s, meeting_id:, checks: [], outcome: {}, computed_at: Time.current.utc.iso8601)
      end

      # A gate that could not be computed: a failed gate with one failed 'report' check naming the error.
      def self.error(message, meeting_id: nil)
        check = Problem.check('report', [Problem.row(:report_error, detail: message.to_s.truncate(500))])
        new(status: 'fail', reason: "error: #{message.to_s.truncate(500)}", meeting_id:, checks: [check], outcome: {},
            computed_at: Time.current.utc.iso8601)
      end

      def self.from_h(hash)
        hash = hash.to_h.stringify_keys
        new(status: hash['status'].to_s, reason: hash['reason'], meeting_id: hash['meeting_id'], checks: Array(hash['checks']),
            outcome: hash['outcome'].to_h, computed_at: hash['computed_at'])
      end

      def pass? = status == 'pass'
      def fail? = status == 'fail'
      def applicable? = status != 'not_applicable'

      def failed_checks = checks.reject { |check| check['passed'] }

      def to_h
        { 'status' => status, 'reason' => reason, 'meeting_id' => meeting_id, 'checks' => checks, 'outcome' => outcome,
          'computed_at' => computed_at }
      end
    end
  end
end
