# frozen_string_literal: true

module Import
  module Committers
    #
    # = MeetingRelayResult
    #
    # Commits MeetingRelayResult entities to the production DB.
    # Converts from DataImportMeetingRelayResult temporary records.
    #
    # Updates of an existing row follow ResultUpdateRules (the disqualification follows the source, back to false
    # included, and so does the note of a row that is not disqualified; 'out_of_race' is cleared only for a PDF
    # source; a zero reaction time never replaces the stored one); the points are written only when positive (a
    # source without them never zeroes the stored ones).
    #
    class MeetingRelayResult
      include LegacyPersistence
      include ResultUpdateRules

      attr_reader :stats, :logger, :sql_log

      # == Params:
      # - stats, logger, sql_log: the shared objects of Import::Committers::Main
      # - pdf_source: true when the source file is a PDF extraction ('_meta.source' == 'pdf_profile', see
      #   Import::Committers::SourceKind): only then a stored 'out_of_race' flag can be cleared
      def initialize(stats:, logger:, sql_log:, pdf_source: false)
        @stats = stats
        @logger = logger
        @sql_log = sql_log
        @pdf_source = pdf_source == true
      end

      def pdf_source? = @pdf_source
      # -----------------------------------------------------------------------

      # Commit a MeetingRelayResult from a data_import record.
      # @param data_import_mrr [GogglesDb::DataImportMeetingRelayResult] the temp record
      # @param program_id [Integer] the resolved meeting_program_id
      # @param season_id [Integer] the season_id for resolving team_affiliation_id
      # Returns the committed row ID or raises an error.
      def commit(data_import_mrr, program_id:, season_id: nil)
        mrr_id = data_import_mrr.meeting_relay_result_id
        model = nil

        # Guard clause: skip if missing required keys
        unless program_id && data_import_mrr.team_id
          msg = "MRR error: missing required keys (program=#{program_id}, team=#{data_import_mrr.team_id})"
          stats[:errors] << msg
          raise StandardError, msg
        end

        attributes = normalize_attributes(data_import_mrr, program_id: program_id, season_id: season_id)

        # If MRR already has a DB ID (matched), update if needed
        if mrr_id.present? && mrr_id.to_i.positive?
          existing = GogglesDb::MeetingRelayResult.find_by(id: mrr_id)
          if existing
            changes = changes_for_update(existing, attributes, clearable: clearable_columns(attributes))
            if changes.any?
              existing.assign_attributes(changes)
              existing.save!
              sql_log << SqlMaker.new(row: existing).log_update(changes)
              stats[:mrrs_updated] += 1
              logger.log_success(entity_type: 'MRR', entity_id: mrr_id, action: 'updated')
              Rails.logger.info("[MRR] Updated ID=#{mrr_id}")
            end
            return mrr_id
          end
        end

        # Create new MRR
        model = GogglesDb::MeetingRelayResult.new(attributes)
        model.save!
        sql_log << SqlMaker.new(row: model).log_insert
        stats[:mrrs_created] += 1
        logger.log_success(entity_type: 'MRR', entity_id: model.id, action: 'created')
        Rails.logger.info("[MRR] Created ID=#{model.id}")
        model.id
      rescue ActiveRecord::RecordInvalid => e
        model_row = e.record || model
        error_details = if model_row
                          GogglesDb::ValidationErrorTools.recursive_error_for(model_row)
                        else
                          e.message
                        end

        entity_key = data_import_mrr.import_key
        stats[:errors] << "MRR error (#{entity_key}): #{error_details}"
        logger.log_validation_error(
          entity_type: 'MeetingRelayResult',
          entity_key: entity_key,
          entity_id: model_row&.id,
          model_row: model_row,
          error: e
        )
        Rails.logger.error("[MRR] ERROR: #{error_details}")
        raise
      end
      # -----------------------------------------------------------------------

      private

      # Resolve team_affiliation_id from team_id and season_id.
      # Memoized per (team_id, season_id): the same pair repeats for every
      # relay result of the same team on the commit path.
      def resolve_team_affiliation_id(team_id, season_id)
        return nil unless team_id && season_id

        key = [team_id.to_i, season_id.to_i]
        @team_affiliation_id_by_key ||= {}
        return @team_affiliation_id_by_key[key] if @team_affiliation_id_by_key.key?(key)

        affiliation = GogglesDb::TeamAffiliation.find_by(
          team_id: team_id,
          season_id: season_id
        )
        @team_affiliation_id_by_key[key] = affiliation&.id
      end
      # -----------------------------------------------------------------------

      def normalize_attributes(data_import_mrr, program_id:, season_id: nil)
        # Resolve team_affiliation_id from team_id and season_id
        team_affiliation_id = resolve_team_affiliation_id(data_import_mrr.team_id, season_id)

        {
          'meeting_program_id' => program_id,
          'team_id' => data_import_mrr.team_id,
          'team_affiliation_id' => team_affiliation_id,
          'rank' => integer_or_nil(data_import_mrr.rank),
          'minutes' => integer_or_nil(data_import_mrr.minutes),
          'seconds' => integer_or_nil(data_import_mrr.seconds),
          'hundredths' => integer_or_nil(data_import_mrr.hundredths),
          'standard_points' => positive_decimal_or_nil(data_import_mrr.standard_points),
          'meeting_points' => positive_decimal_or_nil(data_import_mrr.meeting_points)
        }.compact.merge(outcome_attributes(data_import_mrr))
      end
      # -----------------------------------------------------------------------

      def integer_or_nil(value)
        return nil if value.blank?

        value.to_i
      end

      def decimal_or_nil(value)
        return nil if value.blank?

        value.to_d
      end

      def positive_decimal_or_nil(value)
        decimal = decimal_or_nil(value)
        return nil unless decimal&.positive?

        decimal
      end

      def attributes_changed?(model, new_attributes)
        changes_for_update(model, new_attributes).any?
      end
      # -----------------------------------------------------------------------
    end
  end
end
