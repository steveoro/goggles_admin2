# frozen_string_literal: true

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::RelayCategoryReport
    #
    # Reader of '_meta.populate.relay_categories' (the relay category tally of the Phase 5 build,
    # Phase5::DataIntegrator#relay_categories_report, kept by DataFix::Pipeline#populate_summary) for the Phase 5
    # verdict: the relays left out of the staging (category or gender unknown) and the printed categories that the
    # members' age sum does not fit, with one detail line per listed relay. A missing or malformed tally reads as zero.
    #
    class RelayCategoryReport
      # == Params
      # - report: the stored tally (Hash with String keys) or nil
      def initialize(report)
        @report = report.is_a?(Hash) ? report : {}
      end

      def not_staged = @report['not_staged'].to_i
      def inconsistent = @report['inconsistent'].to_i

      # How many relays were left out, why, and what to do.
      def not_staged_message
        "#{not_staged} relay(s) not staged (category unknown: #{@report['unresolved'].to_i}, gender unknown: " \
          "#{@report['gender_unresolved'].to_i}): use the result PDF, or set the category / the members' gender in the source " \
          'or in Step 3, then rebuild Step 5; or confirm on the commit summary to commit without them'
      end

      def unresolved_details = details_of('unresolved_relays')
      def inconsistent_details = details_of('inconsistent_relays')

      private

      def details_of(list)
        Array(@report[list]).filter_map { |entry| detail(entry) if entry.is_a?(Hash) }
      end

      # "<program key> <team> <relay name> <timing> [(category|gender unknown)]: printed X, age sum N, computed Y"
      # (the facts left out when unknown).
      def detail(entry)
        facts = { 'printed' => entry['printed'], 'age sum' => entry['age_sum'], 'computed' => entry['computed'] }
                .filter_map { |label, value| "#{label} #{value}" if value.present? }
        relay = "#{entry['program_key']} #{entry['team']} #{entry['relay_name']} #{entry['timing']}".squish
        reason = " (#{entry['reason']} unknown)" if entry['reason'].present?
        facts.any? ? "#{relay}#{reason}: #{facts.join(', ')}" : "#{relay}#{reason}"
      end
    end
  end
end
