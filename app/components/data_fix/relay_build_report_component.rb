# frozen_string_literal: true

module DataFix
  #
  # = DataFix::RelayBuildReportComponent
  #
  # Compact card of the Step 5 page listing the relays the Phase 5 build could not place, as recorded in the phase file
  # '_meta.populate' (see DataFix::Pipeline#populate_summary):
  # - 'relay_categories' => 'unresolved_relays' (left out of the staging: category or gender unknown) and
  #   'inconsistent_relays' (printed category not matching the members' ages);
  # - 'ambiguous_relay_bindings' (staged relays of a team that match several stored relays);
  # - 'relay_swimmer_conflicts' (a stored relay leg holding two swimmers).
  #
  # Renders nothing when every list is empty. The lists hold at most 50 rows each, the counters (when stored) tell
  # how many there are in all.
  #
  class RelayBuildReportComponent < ViewComponent::Base
    # == Params
    # - populate: the '_meta.populate' Hash of the phase 5 file (String keys) or nil
    def initialize(populate:)
      super()
      @populate = populate.is_a?(Hash) ? populate : {}
    end

    def render?
      [unresolved, inconsistent, ambiguous, conflicts].any?(&:present?)
    end

    def unresolved = rows_of(categories['unresolved_relays'])
    def inconsistent = rows_of(categories['inconsistent_relays'])
    def ambiguous = rows_of(@populate['ambiguous_relay_bindings'])
    def conflicts = rows_of(@populate['relay_swimmer_conflicts'])

    def unresolved_count = [categories['not_staged'].to_i, unresolved.size].max
    def inconsistent_count = [categories['inconsistent'].to_i, inconsistent.size].max
    def ambiguous_count = [@populate['ambiguous_relay_bindings_count'].to_i, ambiguous.size].max
    def conflicts_count = [@populate['relay_swimmer_conflicts_count'].to_i, conflicts.size].max

    # "3 swimmers" / "1 swimmer" of a stored relay row.
    def stored_relay(row)
      "##{row['id']} #{row['timing']} (#{t('data_fix.wizard.results.relay_build.swimmers', count: row['swimmers'].to_i)})"
    end

    def staged_relay(row)
      "#{row['import_key']} #{row['timing']}".squish
    end

    # Why an unresolved relay was left out.
    def reason_label(row)
      key = row['reason'].to_s == 'gender' ? 'gender' : 'category'
      t("data_fix.wizard.results.relay_build.reason_#{key}")
    end

    # "printed X, age sum N, computed Y" of an unresolved relay (what is known).
    def facts(row)
      t('data_fix.wizard.results.relay_build.facts', printed: row['printed'].presence || '-', computed: row['computed'].presence || '-',
                                                     age_sum: row['age_sum'].presence || '-')
    end

    private

    def categories
      @populate['relay_categories'].is_a?(Hash) ? @populate['relay_categories'] : {}
    end

    def rows_of(list)
      Array(list).grep(Hash)
    end
  end
end
