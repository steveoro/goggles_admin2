# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::RowBuilder
    #
    # Base of the builders of the LT4 result rows (IndividualRows, RelayRows): the shared state (Context, Swimmers,
    # teams dictionary, Warnings) and the outcome fields common to both kinds of row.
    #
    class RowBuilder
      # - teams: the root 'teams' dictionary being built ({ name => { 'name' => name } }).
      def initialize(context:, swimmers:, teams:, warnings:)
        @context = context
        @swimmers = swimmers
        @teams = teams
        @warnings = warnings
      end

      # The gender printed for +result+ (row, then the category text, then the event title), +nil+ when unknown.
      # 'X' only for relays.
      def printed_gender(result, info)
        relay = info[:relay]
        category_gender = Tokens.category_and_gender(result.category.to_s, relay:)&.last
        Values.gender(result.gender, relay:) || Values.gender(category_gender, relay:) || info[:gender]
      end

      protected

      # Ranking, timing, heat, lane, nation, outcome and points, in the crawler's formats ("as printed": no value is
      # invented; a status other than DSQ leaves 'disqualified' false, as the crawlers do).
      #
      # - 'disqualification_notes': the printed DSQ reason (the column name of meeting_individual_results /
      #   meeting_relay_results; staged by Phase 5 as the note);
      # - 'status': the printed outcome marker, as printed ("NP", "Ass.", "RT", "Squal."): Phase 5 reads it with
      #   Import::ResultOutcome (a retired swimmer is stored as disqualified, a no-show is not, and its marker is kept
      #   as the note);
      # - 'out_of_race': true for a swim printed as out of competition: status NC / fuori gara with a time, or the
      #   reader's :out_of_race flag for an "FC" marker next to a ranked row. A not-classified row without a time is
      #   a swimmer who did not swim (the FIN "NON CLASSIFICATI" lists): no flag.
      def outcome(result)
        status = Values.status(result)
        timing = Tokens.timing_lt4(result.timing)
        {
          'ranking' => Tokens.rank(result.rank), 'timing' => timing,
          'heat' => Values.heat(result.heat), 'heat_position' => Tokens.rank(result.heat_rank),
          'lane' => Values.integer(result.lane), 'nation' => Values.text(result.nation),
          'disqualified' => status == 'DSQ',
          'disqualification_notes' => (Values.text(result.dsq_reason) if status == 'DSQ'), 'status' => Values.status_text(result),
          'out_of_race' => (true if (status == 'NC' && timing.present?) || out_of_race_flag?(result)),
          'standard_points' => Tokens.score(result.score)
        }
      end

      def out_of_race_flag?(result)
        Array(result.flags).any? { |flag| flag.code.to_s == 'out_of_race' }
      end

      def add_team(team)
        @teams[team] ||= { 'name' => team } if team
      end

      # Adds a writer note about +result+ to the warnings; returns nil (so that a builder can `return note(...)`).
      def note(result, label, message)
        @warnings.add(message, page: result.page, event: label, who: who(result))
        nil
      end

      def who(result)
        Values.text(result.name) || Values.text(result.relay_name) || Values.text(result.team)
      end
    end
  end
end
