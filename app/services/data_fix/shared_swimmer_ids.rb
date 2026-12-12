# frozen_string_literal: true

module DataFix
  #
  # = DataFix::SharedSwimmerIds
  #
  # Phase 3 keys of DIFFERENT source swimmers bound to the same existing swimmer id: twins or siblings of one team,
  # homonyms on two teams, a wrong fuzzy match (meeting 20158: DODARO MATTEO auto-assigned to DODARO ANDREA's id).
  # Their results would all go to one swimmer, twice in a program when both swam it.
  #
  # One source swimmer may hold several keys (a relay leg printed without gender or year next to its full key, a
  # name in another capitalisation, a team name cut at two widths: "All Round Sport & Wellne" on the relay rows,
  # "All Round Sport & Wellnes" on the individual ones): two keys are the same swimmer (#same_swimmer?) when last and
  # first name match (case and spacing ignored) and year of birth and team match or are missing on either side. Two
  # team names match when they are equal (case and spacing ignored) or when +team_ids+ (team key => team id: the
  # Phase 2 binding, #team_ids_for, or anything answering #[] such as a lambda) gives both the same team id. The
  # gender is ignored.
  #
  # Used by Import::Solvers::SwimmerSolver (an automatic build keeps the id on one swimmer only), by
  # DataFix::Pipeline#refresh_new_swimmers!, by DataFix::Verdicts::Phase3 (review item until the operator confirms
  # every card of the group), by Import::Committers::Swimmer (a new swimmer already committed under another key is
  # not inserted twice: the DB key 'name_and_year' refused the second one, meeting 20186) and by the Step 3 page
  # (#annotate_same_swimmers!); #twice_in_a_program by DataFix::Verdicts::Phase5.
  #
  module SharedSwimmerIds
    module_function

    # [LAST, FIRST, year (Integer or nil), TEAM (or nil)] of a swimmer key, gender dropped; nil when unparseable.
    def identity(key)
      parts = key.to_s.split('|')
      offset = SwimmerKey.swimmer_key_offset(parts)
      last, first, year = parts[offset, 3]
      return nil if last.blank? || first.blank?

      team = team_of(key)
      [normalize(last), normalize(first), year.to_i.positive? ? year.to_i : nil, normalize(team).presence]
    end

    # The team part of a swimmer key, as printed (the Phase 2 team key); nil when the key has none.
    def team_of(key)
      parts = key.to_s.split('|')
      parts[(SwimmerKey.swimmer_key_offset(parts) + 3)..]&.join('|').presence
    end

    # { team key => team id } of the Phase 2 +teams+ bound to a team (first entry of a key wins, as in Phase 2).
    def team_ids_for(teams)
      Array(teams).each_with_object({}) do |team, index|
        index[team['key']] ||= team['team_id'].to_i if team['key'].present? && team['team_id'].to_i.positive?
      end
    end

    # True when the two swimmer keys can be the same source swimmer (see the module comment).
    def same_swimmer?(key_a, key_b, team_ids: nil)
      return true if key_a == key_b

      identity_a = identity(key_a)
      identity_b = identity(key_b)
      return false if identity_a.nil? || identity_b.nil?

      identity_a[0, 2] == identity_b[0, 2] && (identity_a[2].nil? || identity_b[2].nil? || identity_a[2] == identity_b[2]) &&
        same_team?(key_a, key_b, identity_a[3], identity_b[3], team_ids)
    end

    # { swimmer_id => [phase 3 swimmer entries] } for each id held by two swimmers that are not the same one.
    def groups(swimmers, team_ids: nil)
      Array(swimmers).select { |swimmer| swimmer['swimmer_id'].to_i.positive? }
                     .group_by { |swimmer| swimmer['swimmer_id'].to_i }
                     .select { |_swimmer_id, entries| shared?(entries, team_ids:) }
    end

    # The key of a swimmer of +swimmers+ holding +swimmer_id+ that is not the same swimmer as +key+ (nil when none).
    def held_by_another(swimmers, swimmer_id, key, team_ids: nil)
      return nil unless swimmer_id.to_i.positive?

      Array(swimmers).find do |swimmer|
        swimmer['key'] != key && swimmer['swimmer_id'].to_i == swimmer_id.to_i && !same_swimmer?(swimmer['key'], key, team_ids:)
      end&.dig('key')
    end

    # Marks each new swimmer (no id) of +swimmers+ (Phase 3 entries, changed in place) that is the same swimmer as
    # another entry with 'same_swimmer_as' => the key of that entry: a bound one first (the commit gives the new key
    # its id), else the first new one in the list (the commit creates that one and gives the others its id). Any
    # other entry loses the mark. Returns the number of marked entries. In memory only (Step 3 page, Phase 3 verdict).
    def annotate_same_swimmers!(swimmers, team_ids: nil)
      entries = Array(swimmers)
      entries.each { |swimmer| swimmer.delete('same_swimmer_as') }
      entries.each_with_index.count do |swimmer, index|
        next false if swimmer['swimmer_id'].to_i.positive?

        twin = same_swimmer_of(entries, swimmer, index, team_ids)
        twin ? swimmer['same_swimmer_as'] = twin['key'] : false
      end
    end

    # Staged individual results (+mirs+, DataImportMeetingIndividualResult rows) of one swimmer twice in one program
    # (same id, or same key for a new swimmer), as "<program key>: <swimmer keys>": the commit would store both (the
    # rehearsal's 'duplicate_results' check; DataFix::Verdicts::Phase5 'swimmer_twice_in_program').
    def twice_in_a_program(mirs)
      Array(mirs).group_by { |row| [row.meeting_program_key, row.swimmer_id.presence || row.swimmer_key] }
                 .filter_map do |(program_key, swimmer), rows|
                   "#{program_key}: #{rows.map(&:swimmer_key).uniq.join(' + ')}" if swimmer.present? && rows.size > 1
                 end
    end

    # True when +entries+ (one swimmer id) hold two swimmers that are not the same one.
    def shared?(entries, team_ids: nil)
      entries.combination(2).any? { |entry_a, entry_b| !same_swimmer?(entry_a['key'], entry_b['key'], team_ids:) }
    end

    # Two team names of the same swimmer (+team_a+, +team_b+ normalized): equal, missing on one side, or bound to the
    # same team id by +team_ids+.
    def same_team?(key_a, key_b, team_a, team_b, team_ids)
      return true if team_a.nil? || team_b.nil? || team_a == team_b
      return false if team_ids.nil?

      id_a = team_ids[team_of(key_a)].to_i
      id_a.positive? && id_a == team_ids[team_of(key_b)].to_i
    end

    # The entry +swimmer+ (new, at +index+) is the same swimmer as: a bound entry first, else an earlier new one.
    def same_swimmer_of(entries, swimmer, index, team_ids)
      key = swimmer['key']
      return nil if key.blank?

      same = ->(other) { other['key'].present? && other['key'] != key && same_swimmer?(other['key'], key, team_ids:) }
      entries.find { |other| other['swimmer_id'].to_i.positive? && same.call(other) } ||
        entries.first(index).find { |other| other['swimmer_id'].to_i <= 0 && same.call(other) }
    end

    def normalize(value)
      value.to_s.squish.upcase
    end
  end
end
