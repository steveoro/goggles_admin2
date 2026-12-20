# frozen_string_literal: true

module DataFix
  #
  # = DataFix::TwinAnswers
  #
  # The operator's answer on a Step 2 team card or a Step 3 swimmer card about a twin card (0.20.35 swimmers,
  # DataFix::SharedSwimmerIds#new_swimmer_twins; 0.20.36 teams, DataFix::TeamAliases#twin_pairs): 'same:<key>' (the
  # card 'alias_of' => that key: one swimmer or team), 'apart:<key>' ('not_twin_of' => [keys]: two) or 'clear:' (no
  # answer). Stored so that the cards never disagree: 'not_twin_of' goes on both cards, the latest answer about a pair
  # replaces the earlier one on either card, and 'alias_of' always names a card without one (the end of the chain;
  # the cards pointing at the answering one follow it; a loop is never stored).
  #
  module TwinAnswers
    module_function

    # Stores +answer+ given on +entry+ (one of +entries+, the cards of the phase file; changed in place).
    def store!(entry, entries, answer)
      return if entry['key'].blank?

      choice, key = answer.to_s.split(':', 2)
      return clear!(entry, entries) if choice == 'clear'

      other = entries.find { |candidate| candidate['key'].present? && candidate['key'] == key && candidate['key'] != entry['key'] }
      return unless other

      if choice == 'same' then store_same!(entry, other, entries)
      elsif choice == 'apart' then store_apart!(entry, other, entries)
      end
    end

    def store_same!(entry, other, entries)
      drop_apart!(entry, other['key'])
      drop_apart!(other, entry['key'])
      target = root(other, entries)
      # (+other+ already ends on this card: this card stays the one the others point at)
      return entry.delete('alias_of') if target.nil? || target.equal?(entry)

      entry['alias_of'] = target['key']
      entries.each { |candidate| candidate['alias_of'] = target['key'] if candidate['alias_of'] == entry['key'] }
    end

    def store_apart!(entry, other, entries)
      if root(other, entries).equal?(entry)
        other.delete('alias_of')
      elsif root(entry, entries).equal?(root(other, entries))
        entry.delete('alias_of')
      end
      entry['not_twin_of'] = Array(entry['not_twin_of']) | [other['key']]
      other['not_twin_of'] = Array(other['not_twin_of']) | [entry['key']]
    end

    def clear!(entry, entries)
      entry.delete('alias_of')
      entry.delete('not_twin_of')
      entries.each { |candidate| drop_apart!(candidate, entry['key']) if Array(candidate['not_twin_of']).include?(entry['key']) }
    end

    # The card at the end of the 'alias_of' chain of +entry+ (+entry+ itself without one; nil on a loop).
    def root(entry, entries)
      seen = []
      current = entry
      while current['alias_of'].present?
        return nil if seen.include?(current['key'])

        seen << current['key']
        target = entries.find { |candidate| candidate['key'] == current['alias_of'] }
        return current unless target

        current = target
      end
      current
    end

    def drop_apart!(entry, key)
      apart = Array(entry['not_twin_of']) - [key]
      apart.empty? ? entry.delete('not_twin_of') : entry['not_twin_of'] = apart
    end
  end
end
