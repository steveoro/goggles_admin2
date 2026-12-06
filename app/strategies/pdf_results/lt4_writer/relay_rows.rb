# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::RelayRows
    #
    # One LT4 relay result row from a Records::Result, in the crawler's shape:
    #
    #   { 'relay' => true, 'ranking', 'team', 'timing', 'category', 'heat', 'heat_position', 'lane', 'nation',
    #     'disqualified', 'disqualification_notes', 'status', 'out_of_race', 'relay_name', 'gender', 'standard_points',
    #     'laps' => [{ 'distance', 'timing', 'delta', 'swimmer' }, ...] }
    #
    # Phase 5 creates the relay swimmers and the relay laps only from 'laps[].swimmer', so every printed relay member
    # gets one lap row (see Laps.relay), even when the PDF prints no split, and its key in the root 'swimmers'
    # dictionary (relay-only swimmers included). Members inherit the team of the relay; a member's gender is the
    # printed one, else the relay's when the relay is single-gender, else lent (Swimmers#gender_for), else none.
    # Relay gender: printed (row, category text, title), else from the members (both genders => 'X'; all known and
    # equal => that one). Category: the printed code (or age sum) of the season, else the age sum of a complete relay.
    #
    class RelayRows < RowBuilder
      # Notes the printed genders of the members of +result+ (first pass, see Swimmers#remember_gender).
      def remember(result, info)
        team = team_of(result)
        relay_gender = printed_gender(result, info)
        Array(result.swimmers).each do |member|
          name = Values.text(member.name)
          @swimmers.remember_gender(name, @context.year(member.year), team, own_gender(member, relay_gender)) if name
        end
      end

      # => [row, gender] or nil when the relay has neither a team nor a relay name.
      def build(result, info, label)
        team = team_of(result)
        return note(result, label, 'relay without a team left out') unless team

        add_team(team)
        printed = printed_gender(result, info)
        keys, genders = members(result, team, printed, label)
        gender = printed || members_gender(genders)
        note(result, label, "relay gender unknown: Data-Fix files it as a same-sex relay ('S' event key)") unless gender
        category = relay_category(result, info, keys, label)
        head = { 'relay' => true, 'team' => team, 'category' => category, 'gender' => gender }
        [row(result, info, label, head, keys), gender]
      end

      private

      def team_of(result)
        Values.text(result.team) || Values.text(result.relay_name)
      end

      def own_gender(member, relay_gender)
        Values.gender(member.gender) || Values.gender(Tokens.category_and_gender(member.category.to_s)&.last) ||
          (relay_gender if %w[F M].include?(relay_gender))
      end

      # => [keys, genders] of the printed members (nil key for a member without a name).
      def members(result, team, relay_gender, label)
        pairs = Array(result.swimmers).map do |member|
          name = Values.text(member.name)
          next [note(result, label, 'relay member without a name'), nil] unless name

          year = @context.year(member.year)
          gender = @swimmers.gender_for(name, year, team, own_gender(member, relay_gender))
          category, = @context.individual_category(member.category, year)
          [@swimmers.add(name:, year:, team:, gender:, category:), gender]
        end
        [pairs.map(&:first), pairs.map(&:last)]
      end

      def members_gender(genders)
        known = genders.compact.uniq
        return 'X' if known.size > 1
        return known.first if known.size == 1 && genders.none?(&:nil?)

        nil
      end

      # The age sum is used only for a complete relay (all members named and with a year).
      def relay_category(result, info, keys, label)
        complete = keys.size == info[:phases] && keys.none?(&:nil?)
        category, = @context.relay_category(result.category, complete ? keys : [])
        category || note(result, label, 'relay category unresolved (no valid code and no complete age sum): Phase 5 will not stage it')
      end

      # +head+: { 'relay', 'team', 'category', 'gender' }.
      def row(result, info, label, head, keys)
        fields = outcome(result)
        {
          'relay' => true, 'ranking' => fields['ranking'], 'team' => head['team'], 'timing' => fields['timing'],
          'category' => head['category']
        }.merge(fields.except('ranking', 'timing'))
          .merge('relay_name' => Values.text(result.relay_name) || head['team'], 'gender' => head['gender'],
                 'laps' => laps(result, info, label, keys))
          .compact
      end

      def laps(result, info, label, keys)
        return note(result, label, 'relay without members: no relay swimmers to stage') if keys.empty?

        notes = []
        rows = Laps.relay(Values.sorted_laps(result), swimmer_keys: keys, info:, final: Tokens.timing_hundredths(result.timing), notes:)
        notes.each { |message| note(result, label, message) }
        rows
      end
    end
  end
end
