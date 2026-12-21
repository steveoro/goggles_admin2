# frozen_string_literal: true

module DataFix
  #
  # = DataFix::TeamAliases
  #
  # (F5, 0.20.36) One team printed two ways in one source (cut by the column width at two widths, "All Round Sport &
  # Wellne" / "All Round Sport & Wellnes", or two spellings bound to one team, "ASD RN Flegrea" / "ASD RARI NANTES
  # Flegrea") is one team key downstream. From the Phase 2 +teams+ entries (their 'team_id' and the operator's
  # 'alias_of' / 'not_twin_of', DataFix::TwinAnswers), two keys are one team:
  # - on the operator's answer ('alias_of'), joined first;
  # - on their own when both are bound to the same team id, or both are new and one name is the other cut in the
  #   middle of a word with AUTO_LENGTH characters or more (normalised, Import::Solvers::MeetingRoster.shortened?), or
  #   (0.20.42) both are new and their names differ only by case, punctuation or spaces ("Roma-Nuoto Master" /
  #   "ROMA NUOTO MASTER", "CN UISP" / "C.N. Uisp", any length);
  # - never when the group would hold two team ids, or two keys either card calls two teams ('not_twin_of'): such a
  #   join is left out (the rest of the group stays together).
  # The doubtful pairs need the operator's answer (#twin_pairs, a red blocking question on Step 2): one key bound and
  # the other new with one name the other cut short (CUT_LENGTH characters or more) or equal to it once normalised,
  # two new keys cut between two words or under AUTO_LENGTH characters, and an answer that could not be joined.
  # The canonical key of a group: a bound one first, then the longest name, then the first in the list.
  #
  # The aliases are derived on every read, never stored. #rewrite gives a parsed source the canonical team names (in
  # memory: Import::Solvers::SwimmerSolver, Import::Phase5Populator), the commit creates only the canonical teams
  # (Import::Committers::Main), and the groups are an input of Phases 3 and 5 of their own ('p2_aliases',
  # DataFix::Pipeline::Digests), recorded only by a build.
  #
  module TeamAliases
    CUT_LENGTH = Import::Solvers::MeetingRoster::CUT_LENGTH
    # (review of 0.20.36) two new keys cut in the middle of a word are one team on their own from this length only
    AUTO_LENGTH = 20
    # (0.20.42) the pair loops compare only the keys whose normalised names, spaces left out, start with the same
    # PREFIX_LENGTH characters: a cut (#cut_of) needs a shorter name of CUT_LENGTH characters, single spaces and none
    # at the ends, so at least PREFIX_LENGTH without spaces
    PREFIX_LENGTH = (CUT_LENGTH + 1) / 2
    Names = PdfResults::DbComparison::Names
    private_constant :Names

    # The groups of one list of entries: +entries+ (unique keys), +norms+ (key => normalised name), +group_of+ (key =>
    # its group, an Array of entries), +pairs+ (#candidate_pairs).
    Analysis = Data.define(:entries, :norms, :group_of, :pairs)
    private_constant :Analysis

    module_function

    # { alias key => canonical key } of +teams+ (Phase 2 entries).
    def aliases(teams)
      aliases_of(analyse(teams))
    end

    # The unanswered pairs [entry, entry] of +teams+ that need the operator's answer (see the module comment).
    def twin_pairs(teams)
      twin_pairs_of(analyse(teams))
    end

    # The keys of the group of +key+ among +teams+ (+key+ alone when it has none).
    def members(teams, key)
      group = analyse(teams).group_of[key]
      group ? group.pluck('key') : [key]
    end

    # Marks +teams+ in memory (Step 2 page): 'same_team_as' => the canonical key on an alias entry ('same_team_auto' =>
    # true when no operator answer joined it: same team id, or a cut in the middle of a word), 'twin_keys' => the
    # other keys of its open questions. Returns the number of open questions.
    def annotate!(teams)
      entries = Array(teams)
      entries.each { |entry| entry.except!('same_team_as', 'same_team_auto', 'twin_keys') if entry.is_a?(Hash) }
      analysis = analyse(entries)
      aliases_of(analysis).each do |alias_key, canonical_key|
        entry = analysis.group_of[alias_key].find { |candidate| candidate['key'] == alias_key }
        entry['same_team_as'] = canonical_key
        entry['same_team_auto'] = true unless answered_group?(analysis.group_of[alias_key])
      end
      pairs = twin_pairs_of(analysis)
      pairs.each do |entry_a, entry_b|
        (entry_a['twin_keys'] ||= []) << entry_b['key']
        (entry_b['twin_keys'] ||= []) << entry_a['key']
      end
      pairs.size
    end

    # A copy of the parsed +source+ (LT4 or LT2 Hash) where every String equal to an alias key and the team part of
    # every swimmer key ("<gender>|LAST|FIRST|year|<team>", Hash keys included) name the canonical team instead; two
    # Hash keys made equal keep the first entry, completed with the other's values it lacks. +source+ itself when
    # +aliases+ is empty.
    def rewrite(source, aliases)
      return source if aliases.blank?

      rewrite_value(source, aliases)
    end

    def rewrite_value(value, aliases)
      case value
      when Hash
        value.each_with_object({}) do |(key, item), result|
          new_key = key.is_a?(String) ? rename(key, aliases) : key
          new_item = rewrite_value(item, aliases)
          result[new_key] = result.key?(new_key) ? completed(result[new_key], new_item) : new_item
        end
      when Array then value.map { |item| rewrite_value(item, aliases) }
      when String then rename(value, aliases)
      else value
      end
    end

    def rename(text, aliases)
      canonical = aliases[text] || aliases[text.strip]
      return canonical if canonical
      return text unless text.include?('|')

      parts = text.split('|', -1)
      offset = DataFix::SwimmerKey.swimmer_key_offset(parts)
      return text if parts.size < offset + 4

      team = parts[(offset + 3)..].join('|')
      canonical = aliases[team] || aliases[team.strip]
      canonical ? (parts[0, offset + 3] + [canonical]).join('|') : text
    end

    def completed(first, other)
      return first unless first.is_a?(Hash) && other.is_a?(Hash)

      first.merge(other) { |_key, mine, theirs| mine.nil? || mine == '' ? theirs : mine }
    end

    def analyse(teams)
      entries = Array(teams).select { |entry| entry.is_a?(Hash) && entry['key'].present? }.uniq { |entry| entry['key'] }
      norms = entries.to_h { |entry| [entry['key'], Names.norm(entry['key'])] }
      group_of = entries.to_h { |entry| [entry['key'], [entry]] }
      by_key = entries.index_by { |entry| entry['key'] }
      join = lambda do |entry_a, entry_b|
        group_a = group_of[entry_a['key']]
        group_b = group_of[entry_b['key']]
        next if group_a.equal?(group_b) || !joinable?(group_a, group_b)

        merged = group_a + group_b
        merged.each { |entry| group_of[entry['key']] = merged }
      end

      entries.each { |entry| join.call(entry, by_key[entry['alias_of']]) if by_key[entry['alias_of']] }
      pairs = candidate_pairs(entries, norms, by_key)
      pairs.each { |entry_a, entry_b| join.call(entry_a, entry_b) if automatic?(entry_a, entry_b, norms) }
      Analysis.new(entries:, norms:, group_of:, pairs:)
    end

    # (0.20.42) The pairs of +entries+ that can be joined or asked about, in the order of +entries.combination(2)+ (the
    # order of the joins decides which one a "two teams" answer refuses): two keys bound to one team id, two keys whose
    # normalised names start alike (PREFIX_LENGTH), and a key with the one its 'alias_of' names. Every other pair is
    # neither #automatic? nor a #question? nor answered.
    def candidate_pairs(entries, norms, by_key)
      indexed = entries.each_with_index.to_a
      index_of = indexed.to_h { |entry, index| [entry['key'], index] }
      buckets = indexed.group_by { |entry, _index| norms[entry['key']].delete(' ')[0, PREFIX_LENGTH] }.values +
                indexed.select { |entry, _index| bound_id(entry) }.group_by { |entry, _index| bound_id(entry) }.values
      pairs = buckets.flat_map { |bucket| bucket.combination(2).to_a }
      indexed.each do |entry, index|
        target = by_key[entry['alias_of']]
        pairs << [[entry, index], [target, index_of[target['key']]]].sort_by(&:last) if target && !target.equal?(entry)
      end
      pairs.uniq { |(_entry_a, index_a), (_entry_b, index_b)| [index_a, index_b] }
           .sort_by { |(_entry_a, index_a), (_entry_b, index_b)| [index_a, index_b] }
           .map { |(entry_a, _index_a), (entry_b, _index_b)| [entry_a, entry_b] }
    end

    def aliases_of(analysis)
      analysis.group_of.values.uniq(&:object_id).each_with_object({}) do |group, result|
        next if group.size < 2

        canonical = group.min_by { |entry| [bound_id(entry) ? 0 : 1, -analysis.norms[entry['key']].length, analysis.entries.index(entry)] }
        group.each { |entry| result[entry['key']] = canonical['key'] unless entry.equal?(canonical) }
      end
    end

    def twin_pairs_of(analysis)
      analysis.pairs.select do |entry_a, entry_b|
        group_a = analysis.group_of[entry_a['key']]
        group_b = analysis.group_of[entry_b['key']]
        next false if group_a.equal?(group_b)
        # (an answer that could not be joined: two team ids, or a "two teams" answer of another key of the groups)
        next true if answered_pair?(entry_a, entry_b)

        question?(entry_a, entry_b, analysis.norms) && joinable?(group_a, group_b)
      end
    end

    def joinable?(group_a, group_b)
      (group_a + group_b).filter_map { |entry| bound_id(entry) }.uniq.size < 2 && !apart_groups?(group_a, group_b)
    end

    def apart_groups?(group_a, group_b)
      group_a.any? { |entry_a| group_b.any? { |entry_b| apart?(entry_a, entry_b) } }
    end

    def answered_pair?(entry_a, entry_b)
      entry_a['alias_of'] == entry_b['key'] || entry_b['alias_of'] == entry_a['key']
    end

    def answered_group?(group)
      keys = group.to_set { |entry| entry['key'] }
      group.any? { |entry| keys.include?(entry['alias_of']) }
    end

    def automatic?(entry_a, entry_b, norms)
      id_a = bound_id(entry_a)
      id_b = bound_id(entry_b)
      return id_a == id_b if id_a && id_b
      return false if id_a || id_b

      cut = cut_of(norms[entry_a['key']], norms[entry_b['key']])
      cut == :same || (cut == :mid_word && [norms[entry_a['key']].length, norms[entry_b['key']].length].min >= AUTO_LENGTH)
    end

    def question?(entry_a, entry_b, norms)
      id_a = bound_id(entry_a)
      id_b = bound_id(entry_b)
      return false if id_a && id_b

      cut_of(norms[entry_a['key']], norms[entry_b['key']]).present? && !automatic?(entry_a, entry_b, norms)
    end

    # :same (0.20.42: equal once the spaces are left out, at any length), :mid_word, :between_words (or spaces
    # ignored) or nil: how one of two normalised team names is the other cut short
    # (Import::Solvers::MeetingRoster.shortened?, on names normalised once).
    def cut_of(norm_a, norm_b)
      return :same if norm_a.delete(' ').present? && norm_a.delete(' ') == norm_b.delete(' ')

      short, long = [norm_a, norm_b].sort_by(&:length)
      return nil if short.length < CUT_LENGTH || short.length >= long.length
      return nil unless long.start_with?(short) || long.delete(' ').start_with?(short.delete(' '))

      long.start_with?(short) && long[short.length] != ' ' ? :mid_word : :between_words
    end

    def apart?(entry_a, entry_b)
      Array(entry_a['not_twin_of']).include?(entry_b['key']) || Array(entry_b['not_twin_of']).include?(entry_a['key'])
    end

    def bound_id(entry)
      entry['team_id'].to_i.positive? ? entry['team_id'].to_i : nil
    end
  end
end
