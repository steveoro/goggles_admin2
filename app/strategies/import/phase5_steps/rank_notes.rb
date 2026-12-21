# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = RankNotes
    #
    # Reader of the '_meta.ranks' block that Import::Phase5Steps::ProgramRanks writes in the Phase 5 file (its shape
    # is documented there). Read by the Phase 5 verdict, by the Step 5 program cards and by ProgramRanks itself (the
    # printed ranks it changed). A missing, malformed or older block reads as empty.
    #
    class RankNotes
      META_KEY = 'ranks'
      VERSION = 1
      KINDS = %w[individual relay].freeze

      # The notes of the Phase 5 file of +source_path+ (the Step 5 page; empty without a readable file).
      def self.load(source_path)
        new(read_meta(DataFix::SourceResolver.new.default_phase_path_for(source_path, 5))[META_KEY])
      end

      # The swimmer name ("LAST First") of a staged individual row, the team key of a staged relay row.
      def self.label_of(kind, row)
        return row.team_key.to_s.presence || row.import_key if kind.to_s == 'relay'

        parts = row.swimmer_key.to_s.split('|')
        offset = DataFix::SwimmerKey.swimmer_key_offset(parts)
        parts[offset, 2].to_a.compact_blank.join(' ').presence || row.import_key
      end

      # The '_meta' Hash of a Phase 5 file ({} when missing or unreadable).
      def self.read_meta(phase5_path)
        return {} unless File.exist?(phase5_path)

        payload = JSON.parse(File.read(phase5_path))
        meta = payload.is_a?(Hash) ? payload['_meta'] : nil
        meta.is_a?(Hash) ? meta : {}
      rescue JSON::ParserError, SystemCallError
        {}
      end

      attr_reader :block

      # == Params
      # - block: the raw '_meta.ranks' value
      def initialize(block)
        @block = block.is_a?(Hash) && block['version'].to_i == VERSION ? block : {}
      end

      delegate :present?, to: :block
      def recomputed = Array(block['recomputed'])
      def unverified = Array(block['unverified'])
      def recomputed_count = block['recomputed_count'].to_i
      def kept = Array(block['kept'])
      def kept_count = block['kept_count'].to_i

      # (0.20.44) True when the block keeps every printed rank (no program recomputed nor unverified), as a block
      # written for a FINA/LEN source by 0.20.43 or later does; false without a block (the Step 5 alert then asks for a
      # rebuild instead of giving a count).
      def printed_kept? = present? && recomputed_count.zero? && unverified_count.zero?
      def unverified_count = block['unverified_count'].to_i
      def staging = block['staging']

      # { kind => { program key => { 'status' => 'recomputed' | 'unverified' | 'kept', 'missing' => count } } }: every
      # program whose ranks are not the printed ones, could not be checked, or were kept (FINA/LEN; kinds: KINDS).
      def programs
        value = block['programs']
        value.is_a?(Hash) ? value : {}
      end

      # 'recomputed', 'unverified' or nil for a program key of +kind+.
      def status(kind, program_key)
        entry = programs.dig(kind.to_s, program_key.to_s)
        entry.is_a?(Hash) ? entry['status'] : nil
      end

      # Valid DB results the source lacks, for an unverified program.
      def missing_count(kind, program_key)
        entry = programs.dig(kind.to_s, program_key.to_s)
        entry.is_a?(Hash) ? entry['missing'].to_i : 0
      end

      # { import key => printed rank } of the staged rows of +kind+ whose rank ProgramRanks recomputed.
      def printed(kind)
        value = block['printed'].is_a?(Hash) ? block['printed'][kind.to_s] : nil
        value.is_a?(Hash) ? value : {}
      end

      # [[label, printed, computed]] of the +rows+ (staged rows of one program of +kind+) whose rank was recomputed,
      # in rank order (computed = the staged rank).
      def changes(kind, rows)
        map = printed(kind)
        rows.select { |row| map.key?(row.import_key) }
            .sort_by { |row| [row.rank.to_i, row.import_key.to_s] }
            .map { |row| [self.class.label_of(kind, row), map[row.import_key].to_i, row.rank.to_i] }
      end

      # The note of a Step 5 program card: nil for a program whose printed ranks follow the times, else
      # { status: 'recomputed' | 'unverified' | 'kept', changes: #changes, missing: #missing_count }.
      def note_for(kind, program_key, rows)
        status = status(kind, program_key)
        return nil unless %w[recomputed unverified kept].include?(status)

        { status:, changes: status == 'recomputed' ? changes(kind, rows) : [], missing: missing_count(kind, program_key) }
      end
    end
  end
end
