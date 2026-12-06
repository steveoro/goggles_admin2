# frozen_string_literal: true

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::RelayBindingReport
    #
    # Detail lines of the relay binding problems recorded by the Phase 5 build in '_meta.populate'
    # (Import::Phase5Steps::RelayBinder and RelayStager), for the Phase 5 verdict:
    #
    # - 'ambiguous_relay_bindings': the staged relays of a team in a program that match several existing relays
    #   (never bound: the commit refuses them, see Import::Committers::RelayBindingGuard);
    # - 'relay_swimmer_conflicts': an existing relay holding two or more swimmers for one leg.
    #
    module RelayBindingReport
      module_function

      # == Params:
      # - populate: the '_meta.populate' Hash of the phase 5 file
      def ambiguous_details(populate)
        Array(populate['ambiguous_relay_bindings']).filter_map do |row|
          next unless row.is_a?(Hash)

          staged = Array(row['staged']).map { |relay| "#{relay['import_key']} #{relay['timing']}" }.join(', ')
          existing = Array(row['db']).map { |relay| "#{relay['id']} #{relay['timing']} (#{relay['swimmers']} swimmers)" }.join(', ')
          "#{row['program_key']} #{row['team_key']} (program #{row['meeting_program_id']}, team #{row['team_id']}): " \
            "staged #{staged}; existing MRRs #{existing}"
        end
      end

      def swimmer_conflict_details(populate)
        Array(populate['relay_swimmer_conflicts']).filter_map do |row|
          next unless row.is_a?(Hash)

          "relay #{row['meeting_relay_result_id']}, leg #{row['relay_order']}: existing MRS #{Array(row['mrs_ids']).join(', ')}"
        end
      end
    end
  end
end
