# frozen_string_literal: true

require 'set'

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::RelayOverwriteReport
    #
    # The counts and detail lines of the relay overwrite block of a Phase 5 file ('_meta.relay_result_overwrite',
    # DataFix::RelayResultOverwriteReconciler) for the Phase 5 verdict:
    # - #acting: the actions that act with the current modes (corrections with correction on, deletions with purge on);
    # - #corrections_inactive / #deletions_inactive: the ones that do not (their mode is off);
    # - #undecided: the stored relays the reconciler could not pair ('target_conflict': kept);
    # - #duplicate_risk: the stored relays that stay where they are (kept, or their action inactive) while a staged relay
    #   of their team with their exact time is created in another program of the event (that staged relay is the
    #   target of no acting correction): the commit would leave two relays with the same team and time.
    #
    class RelayOverwriteReport
      # Detail lines kept (the counts are complete).
      DETAILS_LIMIT = 20

      #
      # = RelayOverwriteReport::Checks
      #
      # The relay overwrite check of the Phase 5 verdict (DataFix::Verdicts::Phase5 includes it: #meta, #counts and
      # the issue helpers of DataFix::Verdicts::Base). A malformed block reads as none here: the preflight blocks it
      # already ('relay_overwrite_snapshot_invalid').
      #
      module Checks
        private

        def check_relay_overwrite
          key = DataFix::OverwriteMetadata::RELAY_META_KEY
          report = RelayOverwriteReport.new(DataFix::OverwriteMetadata.readable_overwrite(meta[key], key:))
          review!(:relay_overwrite_selected, count: report.acting)
          review!(:relay_overwrite_correction_inactive, count: report.corrections_inactive)
          info!(:relay_overwrite_deletions_inactive, count: report.deletions_inactive)
          review!(:relay_overwrite_undecided, count: report.undecided.size, details: report.undecided_details)
          review!(:relay_overwrite_duplicate_risk, count: report.duplicate_risk.size, details: report.duplicate_risk_details)
          counts.merge!('relay_overwrite_moves' => report.moves, 'relay_overwrite_deletions' => report.deletions)
        end
      end

      # == Params:
      # - overwrite: the block, readable (DataFix::OverwriteMetadata.readable_overwrite) or nil
      def initialize(overwrite)
        @overwrite = overwrite
        @candidates = Array(overwrite&.dig('snapshot', 'candidates'))
        @correction = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
        @purge = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
      end

      def moves = @candidates.count { |candidate| candidate['action'] == 'correct' && @correction }
      def deletions = @candidates.count { |candidate| candidate['action'] == 'delete' && @purge }
      def acting = moves + deletions
      def corrections_inactive = @correction ? 0 : @candidates.count { |candidate| candidate['action'] == 'correct' }
      def deletions_inactive = @purge ? 0 : @candidates.count { |candidate| candidate['action'] == 'delete' }

      def undecided
        @undecided ||= @candidates.select { |candidate| candidate['target_state'] == 'target_conflict' }
      end

      def undecided_details
        undecided.first(DETAILS_LIMIT).map do |candidate|
          "#{relay_label(candidate)}: staged #{Array(candidate['open_import_keys']).join(', ').presence || '-'}"
        end
      end

      # [[candidate, staged import keys created beside it], ...]
      def duplicate_risk
        @duplicate_risk ||= @candidates.filter_map do |candidate|
          next if candidate['target_state'] == 'target_conflict' || acting?(candidate)

          keys = Array(candidate['same_time_import_keys']) - corrected_keys.to_a
          [candidate, keys] if keys.any?
        end
      end

      def duplicate_risk_details
        duplicate_risk.first(DETAILS_LIMIT).map do |candidate, keys|
          "#{relay_label(candidate)}, #{candidate['action']}: staged #{keys.join(', ')} created beside it"
        end
      end

      private

      def acting?(candidate)
        (candidate['action'] == 'correct' && @correction) || (candidate['action'] == 'delete' && @purge)
      end

      # The staged relays an acting correction applies to (not created).
      def corrected_keys
        @corrected_keys ||= @candidates.filter_map { |candidate| candidate['merge_target_import_key'] if candidate['action'] == 'correct' && @correction }.to_set
      end

      def relay_label(candidate)
        "#{candidate['meeting_program_key']} #{candidate['team_name'] || "team #{candidate['team_id']}"} #{candidate['timing']} (MRR #{candidate['id']})"
      end
    end
  end
end
