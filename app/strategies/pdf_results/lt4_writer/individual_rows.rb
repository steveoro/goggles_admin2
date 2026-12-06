# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::IndividualRows
    #
    # One LT4 individual result row from a Records::Result, in the crawler's shape:
    #
    #   { 'ranking', 'swimmer' (key), 'gender', 'team', 'timing', 'category', 'heat', 'heat_position', 'lane', 'nation',
    #     'disqualified', 'disqualification_notes', 'status', 'out_of_race', 'standard_points', 'source_badge', 'laps' }
    #
    # (keys without a value left out). Gender: printed for the row, its category or its event, else lent by the same
    # swimmer elsewhere in the document, else none. Category: the printed code of the season, else computed from the
    # year of birth; an unresolved one is left out with a warning (Phase 5 stages no row without a category).
    #
    class IndividualRows < RowBuilder
      # Notes the printed gender of the swimmer of +result+ (first pass, see Swimmers#remember_gender).
      def remember(result, info)
        name = Values.text(result.name)
        @swimmers.remember_gender(name, @context.year(result.year), Values.text(result.team), printed_gender(result, info)) if name
      end

      # => [row, gender] or nil when the result has no swimmer name.
      def build(result, info, label)
        name = Values.text(result.name)
        return note(result, label, 'result without a swimmer name left out') unless name

        team = Values.text(result.team)
        year = @context.year(result.year)
        category, = @context.individual_category(result.category, year)
        gender = @swimmers.gender_for(name, year, team, printed_gender(result, info))
        check(result, label, team:, category:, name:)
        key = @swimmers.add(name:, year:, team:, gender:, category:)
        add_team(team)
        [row(result, info, label, 'swimmer' => key, 'gender' => gender, 'team' => team, 'category' => category), gender]
      end

      private

      # +head+: { 'swimmer', 'gender', 'team', 'category' }.
      def row(result, info, label, head)
        fields = outcome(result)
        notes = []
        laps = Laps.individual(Values.sorted_laps(result), total: info[:total], notes:)
        notes.each { |message| note(result, label, message) }
        { 'ranking' => fields['ranking'] }.merge(head, 'timing' => fields['timing'])
                                          .merge(fields.except('ranking', 'timing'))
                                          .merge('source_badge' => Values.text(result.badge_code), 'laps' => laps.presence).compact
      end

      def check(result, label, team:, category:, name:)
        note(result, label, 'category unresolved (no valid code and no computable age): Phase 5 will not stage it') unless category
        note(result, label, 'no team printed') unless team
        note(result, label, 'single-word swimmer name') if Swimmers.split(name).last.empty?
      end
    end
  end
end
