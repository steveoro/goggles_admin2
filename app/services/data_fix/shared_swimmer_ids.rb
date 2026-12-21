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
  # gender is ignored. (0.20.35) Two keys are also the same swimmer when one name is the other cut by the column width
  # of the source (Christmas Swim 2026: 'FRANCESCO GIUS' / 'FRANCESCO GIUSEPPE'): same last name, same year and team
  # (present on both sides), no other gender, and the shorter "LAST FIRST" is Import::Solvers::MeetingRoster.shortened?
  # of the longer one with at least MeetingRoster::CUT_LENGTH characters (+cut: false+ leaves this rule out). A new key
  # never takes a bound key's id by the cut alone (the pair is a twin pair, below), and never when the operator called
  # them two swimmers ('not_twin_of' on either card).
  #
  # Two NEW swimmers of one team and year (the cards' years, 0.20.42) that may still be one (#new_swimmer_twins: a
  # shorter first name that is a prefix of the other, or two cards the operator gave the same name), and a new key that
  # is a bound key's name cut short (or the other way round), need the operator's answer on Step 3: the card 'alias_of'
  # => <the other key> (the same swimmer: one row is created or bound, the other key takes its id) or 'not_twin_of' =>
  # [<keys>] (two swimmers; never for two equal names, which the DB key 'name_and_year' refuses).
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
    # (0.20.44) +years+ ([year_a, year_b], the years on the cards) can only keep two keys apart, and only through a key
    # printed without a year: the operator may give a yearless relay key another year (it is then another swimmer). Two
    # keys printed with the same year stay one swimmer whatever a card says (a year corrected on one card is the
    # swimmer's: the commit gives the folded key the corrected year); two keys printed with two years stay apart
    # whatever their cards say (the Step 3 question decides, #new_swimmer_twins, 0.20.42).
    def same_swimmer?(key_a, key_b, team_ids: nil, cut: true, years: nil)
      return true if key_a == key_b

      identity_a = identity(key_a)
      identity_b = identity(key_b)
      return false if identity_a.nil? || identity_b.nil? || years_differ?(identity_a, identity_b, years)

      same_names = identity_a[0, 2] == identity_b[0, 2] && (identity_a[2].nil? || identity_b[2].nil? || identity_a[2] == identity_b[2])
      same_names ||= cut && width_cut?(identity_a, identity_b) && [gender_of(key_a), gender_of(key_b)].compact.uniq.size < 2
      same_names && same_team?(key_a, key_b, identity_a[3], identity_b[3], team_ids)
    end

    # (0.20.35) True when one of two identities ([LAST, FIRST, year, TEAM]) is the other with its name cut by the
    # column width: same last name and year, both with a team, the shorter "LAST FIRST" a cut of the longer one,
    # CUT_LENGTH or longer.
    def width_cut?(identity_a, identity_b)
      return false unless identity_a[0] == identity_b[0] && identity_a[2] && identity_a[2] == identity_b[2] && identity_a[3] && identity_b[3]

      short, long = ["#{identity_a[0]} #{identity_a[1]}", "#{identity_b[0]} #{identity_b[1]}"].sort_by(&:length)
      short.length >= Import::Solvers::MeetingRoster::CUT_LENGTH && Import::Solvers::MeetingRoster.shortened?(short, long)
    end

    # (0.20.35) The pairs of NEW swimmers (+swimmers+: Phase 3 entries, after #annotate_same_swimmers!) of one team,
    # year and last name (and gender, when both have one) whose names may be one swimmer, as "<key> + <key>": one first
    # name a prefix of the other (on the source keys or on the names of the cards), or the same complete name on both
    # cards. A pair is answered when one card points at the other ('same_swimmer_as', from 'alias_of' or the rules
    # above) or lists it in 'not_twin_of' (two swimmers; not for two equal complete names).
    def new_swimmer_twins(swimmers, team_ids: nil)
      twin_pairs(swimmers, team_ids:).map { |entry_a, entry_b| "#{entry_a['key']} + #{entry_b['key']}" }
    end

    # (0.20.35) Marks each entry of +swimmers+ (changed in place, in memory: Step 3 page) in a pair of
    # #new_swimmer_twins with 'twin_keys' => the keys of the other cards; any other entry loses the mark. Returns the
    # number of pairs.
    def annotate_twins!(swimmers, team_ids: nil)
      Array(swimmers).each { |swimmer| swimmer.delete('twin_keys') }
      pairs = twin_pairs(swimmers, team_ids:)
      pairs.each do |entry_a, entry_b|
        (entry_a['twin_keys'] ||= []) << entry_b['key']
        (entry_b['twin_keys'] ||= []) << entry_a['key']
      end
      pairs.size
    end

    # The unanswered pairs of #new_swimmer_twins, as [entry, entry]: two new entries, or a new entry and a bound one
    # whose names are one cut by the column width (the new key never takes a DB swimmer's id by the cut alone).
    def twin_pairs(swimmers, team_ids: nil)
      fresh, bound = Array(swimmers).select { |swimmer| swimmer['key'].present? }.partition { |swimmer| swimmer['swimmer_id'].to_i <= 0 }
      pairs = same_year_pairs(fresh).select { |entry_a, entry_b| twins?(entry_a, entry_b, team_ids) } + bound_cut_pairs(fresh, bound, team_ids)
      pairs.reject { |entry_a, entry_b| answered?(entry_a, entry_b) }
    end

    # (0.20.42) The pairs of +fresh+ (new entries) of one card year (#twins? needs it), in the order of
    # +fresh.combination(2)+: Step 3 of a meeting with hundreds of new swimmers no longer compares every two of them.
    def same_year_pairs(fresh)
      fresh.each_with_index.group_by { |entry, _index| card_year(entry, identity(entry['key'])) }
           .except(nil).values
           .flat_map { |group| group.combination(2).to_a }
           .sort_by { |(_entry_a, index_a), (_entry_b, index_b)| [index_a, index_b] }
           .map { |(entry_a, _index_a), (entry_b, _index_b)| [entry_a, entry_b] }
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
    # its id), else the first new one in the list (the commit creates that one and gives the others its id); with
    # 'same_swimmer_cut' => true when only the cut rule made them one (the card offers "two swimmers"). Any other entry
    # loses the marks. Returns the number of marked entries. In memory only (Step 3 page, Phase 3 verdict).
    # (0.20.42) A new swimmer is compared only with the keys of its last name (#same_swimmer? needs it, by either rule):
    # Step 3 of a 2,000-swimmer meeting no longer compares each new swimmer with every entry.
    def annotate_same_swimmers!(swimmers, team_ids: nil)
      entries = Array(swimmers)
      entries.each { |swimmer| swimmer.except!('same_swimmer_as', 'same_swimmer_cut') }
      by_key = entries.each_with_object({}) { |entry, index| index[entry['key']] ||= entry if entry['key'].present? }
      by_last = entries.each_with_index.group_by { |entry, _index| identity(entry['key'])&.first }
      entries.each_with_index.count do |swimmer, index|
        next false if swimmer['swimmer_id'].to_i.positive?

        last = identity(swimmer['key'])&.first
        twin = same_swimmer_of(swimmer, index, last ? by_last[last] : [], by_key, team_ids)
        next false unless twin

        swimmer['same_swimmer_as'] = twin['key']
        swimmer['same_swimmer_cut'] = true unless twin['key'] == swimmer['alias_of'] ||
                                                  same_swimmer?(twin['key'], swimmer['key'], team_ids:, cut: false, years: card_years(twin, swimmer))
        true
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

    # The entry +swimmer+ (new, at +index+) is the same swimmer as: the entry its 'alias_of' names (the operator's
    # answer, looked up in +by_key+: the first entry of each key), else a bound entry (not by the cut rule alone), else
    # the new one with the longest name (the whole one of a cut name; on equal lengths an earlier one), so the commit
    # creates the swimmer with the whole name; never an entry the operator called another swimmer (#apart?). The
    # bound and new candidates are +candidates+ ([entry, list index] pairs of its last name, in list order).
    def same_swimmer_of(swimmer, index, candidates, by_key, team_ids)
      key = swimmer['key']
      return nil if key.blank?

      alias_target = by_key[swimmer['alias_of']] if swimmer['alias_of'].present? && swimmer['alias_of'] != key
      return alias_target if alias_target

      same = lambda do |other, cut|
        other['key'].present? && other['key'] != key && !apart?(swimmer, other) &&
          same_swimmer?(other['key'], key, team_ids:, cut:, years: card_years(other, swimmer))
      end
      candidates.find { |other, _other_index| other['swimmer_id'].to_i.positive? && same.call(other, false) }&.first ||
        better_new_twin(candidates, key, index, ->(other) { same.call(other, true) })
    end

    # True when the operator called the two entries two swimmers ('not_twin_of' on either card).
    def apart?(entry_a, entry_b)
      Array(entry_a['not_twin_of']).include?(entry_b['key']) || Array(entry_b['not_twin_of']).include?(entry_a['key'])
    end

    # The gender part of a swimmer key, upcased (nil when the key has none).
    def gender_of(key)
      first = key.to_s.split('|').first.to_s
      first.match?(/\A[MF]\z/i) ? first.upcase : nil
    end

    # [new entry, bound entry] of +fresh+ and +bound+ whose names are one cut by the column width (same last name, year,
    # team and gender), the bound entries looked up by last name and year. (0.20.44) The years of the cards.
    def bound_cut_pairs(fresh, bound, team_ids)
      by_name = bound.group_by { |entry| card_identity(entry)&.values_at(0, 2) }
      fresh.flat_map do |entry|
        identity_a = card_identity(entry)
        next [] unless identity_a

        Array(by_name[identity_a.values_at(0, 2)]).filter_map do |bound_entry|
          identity_b = card_identity(bound_entry)
          [entry, bound_entry] if width_cut?(identity_a, identity_b) && same_gender?(entry, bound_entry) &&
                                  same_team?(entry['key'], bound_entry['key'], identity_a[3], identity_b[3], team_ids)
        end
      end
    end

    # The new entry of +candidates+ ([entry, list index] pairs) that +same+ (a lambda) says is the swimmer of +key+ (at
    # +index+) with a longer name, or the same length and earlier in the list; nil when +key+ holds the longest name.
    def better_new_twin(candidates, key, index, same)
      own = name_length(key)
      better = candidates.filter_map do |other, other_index|
        next unless other['swimmer_id'].to_i <= 0 && other['alias_of'].blank? && same.call(other)

        length = name_length(other['key'])
        [other, -length, other_index] if length > own || (length == own && other_index < index)
      end
      better.min_by { |_other, length, other_index| [length, other_index] }&.first
    end

    def name_length(key) = identity(key)&.values_at(0, 1)&.join(' ').to_s.length

    # Two new entries of one team, year, last name (and gender) whose first names may be one swimmer's (see
    # #new_swimmer_twins). (0.20.42) The years are the cards' (the key's when the card has none): the commit's DB key
    # 'name_and_year' reads the cards.
    def twins?(entry_a, entry_b, team_ids)
      identity_a = identity(entry_a['key'])
      identity_b = identity(entry_b['key'])
      return false if identity_a.nil? || identity_b.nil?

      year = card_year(entry_a, identity_a)
      return false if year.nil? || year != card_year(entry_b, identity_b)
      return false unless same_gender?(entry_a, entry_b) && same_team?(entry_a['key'], entry_b['key'], identity_a[3], identity_b[3], team_ids)

      same_complete_name?(entry_a, entry_b) ||
        [[identity_a, identity_b], [card_names(entry_a, identity_a), card_names(entry_b, identity_b)]].any? do |names_a, names_b|
          names_a[0] == names_b[0] && prefix?(names_a[1], names_b[1])
        end
    end

    # The pair is answered: one card points at the other, or a card lists the other as another swimmer.
    def answered?(entry_a, entry_b)
      return true if entry_a['same_swimmer_as'] == entry_b['key'] || entry_b['same_swimmer_as'] == entry_a['key']
      return false if same_complete_name?(entry_a, entry_b)

      apart?(entry_a, entry_b)
    end

    def same_gender?(entry_a, entry_b)
      gender_a = entry_a['gender_type_code'].presence || entry_a['key'].to_s.split('|').first.presence
      gender_b = entry_b['gender_type_code'].presence || entry_b['key'].to_s.split('|').first.presence
      gender_a.nil? || gender_b.nil? || gender_a.to_s.upcase == gender_b.to_s.upcase
    end

    def same_complete_name?(entry_a, entry_b)
      name_a = normalize(entry_a['complete_name'])
      name_a.present? && name_a == normalize(entry_b['complete_name'])
    end

    # The year of birth on the card (the operator may have edited it), the key's when the card has none (nil for an
    # unparseable key, +identity+ nil).
    def card_year(entry, identity)
      return nil if identity.nil?

      entry['year_of_birth'].to_i.positive? ? entry['year_of_birth'].to_i : identity[2]
    end

    # (0.20.44) +identity+ with +year+ in place of a missing year, when positive (nil for a nil +identity+): a key
    # printed with a year keeps it (see #same_swimmer?).
    def with_year(identity, year)
      return identity if identity.nil? || identity[2] || !year.to_i.positive?

      identity.dup.tap { |copy| copy[2] = year.to_i }
    end

    # (0.20.44) True when the years of two identities, a key printed without one taking its card year of +years+
    # (when positive), are both known and differ.
    def years_differ?(identity_a, identity_b, years)
      year_a, year_b = [identity_a[2], identity_b[2]].zip(Array(years)).map do |key_year, card_year|
        key_year || (card_year.to_i if card_year.to_i.positive?)
      end
      year_a.present? && year_b.present? && year_a != year_b
    end

    # (0.20.44) The identity of the key of +entry+, with the year of its card when the key prints none.
    def card_identity(entry) = with_year(identity(entry['key']), entry['year_of_birth'])

    # (0.20.44) [year of the card of +entry_a+, of +entry_b+] for #same_swimmer? (nil when a card has none).
    def card_years(entry_a, entry_b) = [entry_a, entry_b].map { |entry| entry['year_of_birth'].to_i.positive? ? entry['year_of_birth'].to_i : nil }

    # [LAST, FIRST] as on the card (the operator may have edited them), the key's when blank.
    def card_names(entry, identity)
      [normalize(entry['last_name']).presence || identity[0], normalize(entry['first_name']).presence || identity[1]]
    end

    def prefix?(first_a, first_b)
      short, long = [first_a.to_s, first_b.to_s].sort_by(&:length)
      short.present? && long.start_with?(short)
    end

    def normalize(value)
      value.to_s.squish.upcase
    end
  end
end
