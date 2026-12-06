# frozen_string_literal: true

module Import
  module Committers
    #
    # = MeetingIndividualResult
    #
    # Commits MeetingIndividualResult entities to the production DB.
    # Converts from DataImportMeetingIndividualResult temporary records.
    #
    # Updates of an existing row follow ResultUpdateRules (the disqualification follows the source, back to false
    # included, and so does the note of a row that is not disqualified; 'out_of_race' is cleared only for a PDF
    # source; a zero reaction time or zero points never replace the stored ones).
    #
    class MeetingIndividualResult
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

      # Commit a MeetingIndividualResult from a data_import record.
      # Assumes all parent bindings (program, swimmer, badge, team) have already been set inside the data_import row itself.
      #
      # @param data_import_mir [GogglesDb::DataImportMeetingIndividualResult] the temp record
      # @param season_id [Integer] the season_id for resolving team_affiliation_id (if needed)
      # Returns the committed row ID or raises an error.
      #
      def commit(data_import_mir, season_id:)
        mir_id = data_import_mir.meeting_individual_result_id

        # Guard clause: skip if missing required keys
        unless season_id
          msg = "MIR error: missing season_id (#{data_import_mir.inspect})"
          stats[:errors] << msg
          raise StandardError, msg
        end

        attributes = normalize_attributes(data_import_mir, season_id: season_id)

        # If MIR already has a DB ID (matched), update if needed
        if mir_id.present? && mir_id.to_i.positive?
          existing = GogglesDb::MeetingIndividualResult.find_by(id: mir_id)
          if existing
            changes = changes_for_update(existing, attributes, clearable: clearable_columns(attributes))
            if changes.any?
              existing.assign_attributes(changes)
              existing.save!
              sql_log << SqlMaker.new(row: existing).log_update(changes)
              stats[:mirs_updated] += 1
              logger.log_success(entity_type: 'MIR', entity_id: mir_id, action: 'updated')
              Rails.logger.info("[MIR] Updated ID=#{mir_id}")
            end
            return mir_id
          end
        end

        # Create new MIR
        model = GogglesDb::MeetingIndividualResult.new(attributes)
        model.save!
        sql_log << SqlMaker.new(row: model).log_insert
        stats[:mirs_created] += 1
        logger.log_success(entity_type: 'MIR', entity_id: model.id, action: 'created')
        Rails.logger.info("[MIR] Created ID=#{model.id}")
        model.id
      rescue ActiveRecord::RecordInvalid => e
        model_row = e.record || model
        error_details = if model_row
                          GogglesDb::ValidationErrorTools.recursive_error_for(model_row)
                        else
                          e.message
                        end

        entity_key = data_import_mir.import_key
        stats[:errors] << "MIR error (#{entity_key}): #{error_details}"
        logger.log_validation_error(
          entity_type: 'MeetingIndividualResult',
          entity_key: entity_key,
          entity_id: model_row&.id,
          model_row: model_row,
          error: e
        )
        Rails.logger.error("[MIR] ERROR: #{error_details}")
        raise
      end
      # -----------------------------------------------------------------------

      private

      # Resolve team_affiliation_id from team_id and season_id.
      # Must be called after badge_id is resolved (badge has season reference).
      # Memoized per (team_id, season_id): the same pair repeats for every
      # result of the same team on the commit path.
      def resolve_team_affiliation_id(team_id, season_id)
        return nil unless team_id && season_id

        key = [team_id.to_i, season_id.to_i]
        @team_affiliation_id_by_key ||= {}
        return @team_affiliation_id_by_key[key] if @team_affiliation_id_by_key.key?(key)

        affiliation = GogglesDb::TeamAffiliation.find_by(
          team_id: team_id,
          season_id: season_id
        )
        raise StandardError, "Unable to resolve team_affiliation for team_id: #{team_id}, season_id: #{season_id}." if affiliation.blank?

        @team_affiliation_id_by_key[key] = affiliation.id
      end
      # -----------------------------------------------------------------------

      def normalize_attributes(data_import_mir, season_id: nil)
        # Resolve team_affiliation_id from team_id and season_id
        team_affiliation_id = resolve_team_affiliation_id(data_import_mir.team_id, season_id)

        {
          'meeting_program_id' => data_import_mir.meeting_program_id,
          'swimmer_id' => data_import_mir.swimmer_id,
          'team_id' => data_import_mir.team_id,
          'team_affiliation_id' => team_affiliation_id,
          'badge_id' => data_import_mir.badge_id,
          'rank' => integer_or_nil(data_import_mir.rank),
          'minutes' => integer_or_nil(data_import_mir.minutes),
          'seconds' => integer_or_nil(data_import_mir.seconds),
          'hundredths' => integer_or_nil(data_import_mir.hundredths),
          'standard_points' => positive_decimal_or_nil(data_import_mir.standard_points),
          'meeting_points' => positive_decimal_or_nil(data_import_mir.meeting_points),
          'goggle_cup_points' => positive_decimal_or_nil(data_import_mir.goggle_cup_points)
        }.compact.merge(outcome_attributes(data_import_mir))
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
      # -----------------------------------------------------------------------

      def attributes_changed?(model, new_attributes)
        changes_for_update(model, new_attributes).any?
      end
      # -----------------------------------------------------------------------
    end
  end
end
