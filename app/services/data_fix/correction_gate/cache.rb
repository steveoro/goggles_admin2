# frozen_string_literal: true

require 'digest'

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::Cache
    #
    # The last Result of a source in an ops snapshot ('data_fix.correction_gate:<sha1 of the source path>'), reused
    # while its fingerprint matches and it is younger than TTL, like the verdict cache of DataFix::Pipeline: the
    # source and phase files (mtime, size), the staging rows (count and last update per table), the DB generation of
    # the local commits, the meeting's results (count, last update and last id of its individual and relay results),
    # the meeting id and VERSION. Without the ops DB the gate is computed every time. Never raises.
    #
    class Cache
      TTL = 15.minutes

      def self.key(source_path) = "data_fix.correction_gate:#{Digest::SHA1.hexdigest(source_path.to_s)}"

      # +gate+: the CorrectionGate to run on a miss.
      def initialize(gate)
        @gate = gate
        @pipeline = gate.pipeline
      end

      # The cached Result, or the block's one (stored). +refresh+: skip the cached one.
      def fetch(refresh: false)
        current = fingerprint
        stored = refresh ? nil : read
        return Result.from_h(stored['result']) if fresh?(stored, current)

        yield.tap { |result| write(result, current) }
      end

      def fingerprint
        files = [@pipeline.source_path, *(1..5).map { |phase| @pipeline.phase_path(phase) }]
        parts = files.map { |path| File.exist?(path) ? [File.mtime(path).to_r.to_s, File.size(path)] : nil }
        parts.push(staging, DataFix::Pipeline.db_generation, meeting_results, @gate.meeting_id, VERSION)
        Digest::SHA256.hexdigest(parts.inspect)
      end

      private

      def fresh?(stored, current)
        return false unless stored.is_a?(Hash) && stored['fingerprint'] == current && stored['result'].is_a?(Hash)

        Time.zone.parse(stored['stored_at'].to_s).to_i > TTL.ago.to_i
      rescue ArgumentError
        false
      end

      def read
        Ops.safely { Ops::Snapshot.read(self.class.key(@pipeline.source_path))&.payload if Ops.available? }
      end

      def write(result, current)
        payload = { 'fingerprint' => current, 'stored_at' => Time.current.utc.iso8601, 'result' => result.to_h }
        Ops.safely { Ops::Snapshot.write!(self.class.key(@pipeline.source_path), payload, source: 'DataFix::CorrectionGate') if Ops.available? }
      end

      def staging
        DataFix::StagingPurger::TABLES.values.map do |table|
          table.where(phase_file_path: @pipeline.source_path).pick(Arel.sql('COUNT(*)'), Arel.sql('MAX(updated_at)'))
        end
      end

      def meeting_results
        [GogglesDb::MeetingIndividualResult, GogglesDb::MeetingRelayResult].map do |model|
          table = model.table_name
          model.unscoped.joins("JOIN meeting_programs ON meeting_programs.id = #{table}.meeting_program_id")
               .joins(PdfResults::DbComparison::DbRows::PROGRAM_JOINS).where(meeting_sessions: { meeting_id: @gate.meeting_id })
               .pick(Arel.sql('COUNT(*)'), Arel.sql("MAX(#{table}.updated_at)"), Arel.sql("MAX(#{table}.id)"))
        end
      end
    end
  end
end
