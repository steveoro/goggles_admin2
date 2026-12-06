# frozen_string_literal: true

module Import
  module Committers
    #
    # = LapSweeper
    #
    # Phase 6 collaborator of Import::Committers::Main (correction mode only): for the existing results this commit
    # updates or moves (a staged row bound to them, or a correction in place), the laps stored with a zero time (zero
    # cumulative time and zero delta, NULL counting as zero) whose length is not among the timed staged laps of that
    # result are deleted: the source is the truth for the laps of a result it carries.
    #
    # Each deletion is logged (ids, result id and the zero-time conditions: a replay where the lap has a time deletes
    # nothing) and counted in stats[:laps_swept].
    #
    # @author Steve A.
    #
    class LapSweeper
      TIMING_COLUMNS = %w[minutes seconds hundredths minutes_from_start seconds_from_start hundredths_from_start].freeze
      # The zero-time condition (NULL counts as zero).
      ZERO_TIME_SQL = TIMING_COLUMNS.map { |column| "COALESCE(`#{column}`, 0) = 0" }.join(' AND ').freeze

      attr_reader :sql_log, :stats, :logger

      # == Params:
      # - sql_log, stats, logger: the shared objects of Import::Committers::Main
      def initialize(sql_log:, stats:, logger:)
        @sql_log = sql_log
        @stats = stats
        @logger = logger
      end

      # The lengths of the staged laps (GogglesDb::DataImportLap) carrying a time (a cumulative time or a delta).
      def self.timed_lengths(staged_laps)
        Array(staged_laps).select { |lap| TIMING_COLUMNS.any? { |column| lap.public_send(column).to_i.positive? } }
                          .filter_map { |lap| lap.length_in_meters.to_i if lap.length_in_meters.to_i.positive? }.uniq
      end

      # Deletes the zero-time laps of every result of +targets+ ({ result id => timed staged lap lengths }) whose
      # length is not listed. Returns the number of laps deleted.
      def sweep!(targets)
        Array(targets).sum { |result_id, lengths| sweep_result!(result_id.to_i, Array(lengths)) }
      end

      private

      def sweep_result!(result_id, lengths)
        scope = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: result_id).where(ZERO_TIME_SQL)
        scope = scope.where.not(length_in_meters: lengths) if lengths.any?
        ids = scope.order(:id).pluck(:id)
        return 0 if ids.empty?

        sql = "DELETE FROM `laps` WHERE `id` IN (#{ids.join(', ')}) AND `meeting_individual_result_id` = #{result_id} " \
              "AND #{ZERO_TIME_SQL};"
        sql_log << sql
        GogglesDb::Lap.connection.delete(sql)
        stats[:laps_swept] = stats[:laps_swept].to_i + ids.size
        ids.each { |id| logger.log_success(entity_type: 'Lap', entity_id: id, action: "zero-time lap of MIR #{result_id} removed") }
        ids.size
      end
    end
  end
end
