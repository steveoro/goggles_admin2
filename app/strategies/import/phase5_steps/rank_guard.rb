# frozen_string_literal: true

require 'set'

module Import
  module Phase5Steps
    #
    # = RankGuard
    #
    # Partial-source guard of Import::Phase5Steps::ProgramRanks: the valid results (Recompute::CompetitionRanking
    # rule, the engine's +valid_for_ranking+ scope) that a DB program holds and that the source does not carry. A
    # program with such rows keeps its printed ranks: ranks recomputed over the staged rows alone would be wrong.
    #
    # A valid DB row is carried by the source when a staged row of the source (any program) is bound to it, or when
    # the overwrite block of its kind moves it ('correct' with correction on) or deletes it ('delete' with purge on):
    # '_meta.individual_result_overwrite' for the individual results, '_meta.relay_result_overwrite' for the relays
    # (DataFix::RelayResultOverwriteReconciler). Only the stored candidate ids and actions of the blocks are read
    # (DataFix::OverwriteMetadata public API).
    #
    # One instance per ProgramRanks run: one query per kind for the valid DB rows of all the staged programs.
    #
    class RankGuard
      # == Params
      # - staged: { 'individual' => staged MIR rows, 'relay' => staged MRR rows } (all the rows of the source)
      # - overwrite: the raw '_meta.individual_result_overwrite' block of the Phase 5 file (nil when missing)
      # - relay_overwrite: the raw '_meta.relay_result_overwrite' block (nil when missing)
      def initialize(staged:, overwrite:, relay_overwrite: nil)
        @staged = staged
        @overwrites = { 'individual' => overwrite, 'relay' => relay_overwrite }
        @valid_db_rows = {}
      end

      # Ids of the valid DB results of the programs of +rows+ (the staged rows of one program of +kind+) that the
      # source does not carry, sorted. Empty for a program without a DB id (a new program).
      def missing_ids(kind, rows)
        program_ids = rows.filter_map(&:meeting_program_id).uniq
        return [] if program_ids.empty?

        program_ids.flat_map { |program_id| valid_db_rows(kind)[program_id] || [] }
                   .reject { |id| carried_ids(kind).include?(id) }
                   .uniq.sort
      end

      private

      # { meeting_program_id => [valid result ids] } for every program bound by a staged row of +kind+.
      def valid_db_rows(kind)
        @valid_db_rows[kind] ||= begin
          program_ids = Array(@staged[kind]).filter_map(&:meeting_program_id).uniq
          model = kind == 'relay' ? GogglesDb::MeetingRelayResult : GogglesDb::MeetingIndividualResult
          rows = program_ids.empty? ? [] : model.valid_for_ranking.where(meeting_program_id: program_ids).pluck(:meeting_program_id, :id)
          rows.each_with_object({}) { |(program_id, id), index| (index[program_id] ||= []) << id }
        end
      end

      def carried_ids(kind)
        (@carried_ids ||= {})[kind] ||= bound_ids(kind) | leaving_ids(kind)
      end

      def bound_ids(kind)
        column = kind == 'relay' ? :meeting_relay_result_id : :meeting_individual_result_id
        Array(@staged[kind]).filter_map { |row| row.public_send(column).to_i if row.public_send(column).to_i.positive? }.to_set
      end

      # Existing results of +kind+ the overwrite block of that kind moves to their program or deletes, as stored now
      # (modes included).
      def leaving_ids(kind)
        key = kind == 'relay' ? DataFix::OverwriteMetadata::RELAY_META_KEY : DataFix::OverwriteMetadata::META_KEY
        overwrite = DataFix::OverwriteMetadata.readable_overwrite(@overwrites[kind], key:)
        return Set.new unless overwrite

        correction = DataFix::OverwriteMetadata.correction_enabled?(overwrite)
        purge = DataFix::OverwriteMetadata.purge_enabled?(overwrite)
        Array(overwrite.dig('snapshot', 'candidates')).filter_map do |candidate|
          action = candidate['action'].to_s
          candidate['id'].to_i if (action == 'correct' && correction) || (action == 'delete' && purge)
        end.to_set
      end
    end
  end
end
