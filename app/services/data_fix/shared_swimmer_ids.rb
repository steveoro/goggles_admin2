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
  # name in another capitalisation): two keys are the same swimmer (#same_swimmer?) when last and first name match
  # (case and spacing ignored) and year of birth and team match or are missing on either side. The gender is ignored.
  #
  # Used by Import::Solvers::SwimmerSolver (an automatic build keeps the id on one swimmer only), by
  # DataFix::Pipeline#refresh_new_swimmers! and by DataFix::Verdicts::Phase3 (review item until the operator confirms
  # every card of the group); #twice_in_a_program by DataFix::Verdicts::Phase5.
  #
  module SharedSwimmerIds
    module_function

    # [LAST, FIRST, year (Integer or nil), TEAM (or nil)] of a swimmer key, gender dropped; nil when unparseable.
    def identity(key)
      parts = key.to_s.split('|')
      offset = SwimmerKey.swimmer_key_offset(parts)
      last, first, year = parts[offset, 3]
      return nil if last.blank? || first.blank?

      team = parts[(offset + 3)..]&.join('|')
      [normalize(last), normalize(first), year.to_i.positive? ? year.to_i : nil, normalize(team).presence]
    end

    # True when the two swimmer keys can be the same source swimmer (see the module comment).
    def same_swimmer?(key_a, key_b)
      return true if key_a == key_b

      identity_a = identity(key_a)
      identity_b = identity(key_b)
      return false if identity_a.nil? || identity_b.nil?

      identity_a[0, 2] == identity_b[0, 2] &&
        [2, 3].all? { |index| identity_a[index].nil? || identity_b[index].nil? || identity_a[index] == identity_b[index] }
    end

    # { swimmer_id => [phase 3 swimmer entries] } for each id held by two swimmers that are not the same one.
    def groups(swimmers)
      Array(swimmers).select { |swimmer| swimmer['swimmer_id'].to_i.positive? }
                     .group_by { |swimmer| swimmer['swimmer_id'].to_i }
                     .select { |_swimmer_id, entries| shared?(entries) }
    end

    # The key of a swimmer of +swimmers+ holding +swimmer_id+ that is not the same swimmer as +key+ (nil when none).
    def held_by_another(swimmers, swimmer_id, key)
      return nil unless swimmer_id.to_i.positive?

      Array(swimmers).find do |swimmer|
        swimmer['key'] != key && swimmer['swimmer_id'].to_i == swimmer_id.to_i && !same_swimmer?(swimmer['key'], key)
      end&.dig('key')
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
    def shared?(entries)
      entries.combination(2).any? { |entry_a, entry_b| !same_swimmer?(entry_a['key'], entry_b['key']) }
    end

    def normalize(value)
      value.to_s.squish.upcase
    end
  end
end
