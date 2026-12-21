# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = ProgramRanks
    #
    # Phase 5 step run AFTER the binding passes (DataFix::Pipeline::Recipes.build_phase5: populate, auto-verify,
    # overwrite refresh, then this step): checks the ranks of every staged program, individual and relay, against
    # the one rank rule (Recompute::CompetitionRanking) and corrects them. Per program (the staged rows of one
    # program key, see RankPlan):
    # - a row not valid for ranking (disqualified, out of race, no time) holds rank 0 (already so when staged);
    # - when the ranks of the valid rows are the competition ranking of their times, nothing changes;
    # - otherwise the ranks are recomputed ('recomputed'), unless the DB program holds valid results that the source
    #   does not carry (RankGuard): the printed ranks are then kept ('unverified');
    # - on a FINA or LEN source (Recompute::International: only the Italian swimmers are imported, the ranks are the
    #   official places of every nation) the printed ranks are always kept ('kept'), never recomputed.
    # The events marked "ranks": "heat" | "event" are ranked while staging (RankAssigner#assign!): consistent here.
    #
    # The step can run again at any time (cheap, idempotent; the caller holds the build lease of the source): it
    # keeps the printed rank of every row it changed in '_meta.ranks', so after a change of an overwrite action or
    # of a binding it restores the printed ranks of a program that became unverified and recomputes one that became
    # complete. Printed ranks are taken from the block only for the staging run they were read from ('staging':
    # the newest staging row creation times); a rebuilt staging starts again from the printed ranks.
    #
    # == '_meta.ranks' (read through RankNotes)
    #   { 'version' => 1, 'staging' => '<token>',
    #     'recomputed' => [{ 'program_key', 'relay', 'rows' => [{ 'import_key', 'name', 'time', 'printed', 'computed' }],
    #                        'rows_count' }] (first LIST_LIMIT programs; rows: the valid rows whose printed rank differs),
    #     'recomputed_count' => n,
    #     'unverified' => [same entries (computed: what a recompute would give) + 'missing_count', 'missing_ids'],
    #     'unverified_count' => n,
    #     'kept' => [same entries as 'recomputed'], 'kept_count' => n (FINA/LEN source: printed ranks kept),
    #     'programs' => { kind => { program key => { 'status', 'missing' } } } (every program not consistent),
    #     'printed' => { kind => { import key => printed rank } } (every row whose rank was recomputed) }
    # The stats (#call, merged in the Phase 5 build stats) hold the same two lists and counts:
    # :ranks_recomputed, :ranks_recomputed_count, :ranks_unverified, :ranks_unverified_count.
    #
    class ProgramRanks
      # Programs kept in each list, rows kept in each program entry, missing DB ids kept in an unverified entry.
      LIST_LIMIT = 50
      ROWS_LIMIT = 30
      MISSING_IDS_LIMIT = 10
      MODELS = { 'individual' => 'GogglesDb::DataImportMeetingIndividualResult',
                 'relay' => 'GogglesDb::DataImportMeetingRelayResult' }.freeze

      # Runs the step on the Phase 5 file of +pipeline+ (+fresh+: the staging was just rebuilt). Returns the stats.
      def self.refresh!(pipeline, fresh: false)
        new(source_path: pipeline.source_path, phase5_path: pipeline.phase_path(5), fresh:,
            international: Recompute::International.season?(pipeline.season)).call
      end

      # True when a run would change a staged rank or the stored program statuses (read-only).
      def self.stale?(pipeline)
        new(source_path: pipeline.source_path, phase5_path: pipeline.phase_path(5),
            international: Recompute::International.season?(pipeline.season)).stale?
      end

      # == Params
      # - source_path: the staging rows of this source (phase_file_path)
      # - phase5_path: its Phase 5 file ('_meta.ranks' read and written, the overwrite blocks of '_meta' read)
      # - fresh: true to ignore the printed ranks stored by an earlier run
      # - international: true for a FINA or LEN source (printed ranks always kept)
      def initialize(source_path:, phase5_path:, fresh: false, international: false)
        @source_path = source_path
        @phase5_path = phase5_path
        @fresh = fresh
        @international = international
      end

      # Writes the ranks and stores '_meta.ranks' (nothing when nothing is staged). Returns #stats.
      def call
        return stats if nothing_staged?

        apply!
        store_block!
        stats
      end

      def stale?
        return false if nothing_staged?

        plans.any? { |plan| plan.changes.any? } || stored.programs != programs_map
      end

      def stats
        { ranks_recomputed: recomputed_list.first(LIST_LIMIT), ranks_recomputed_count: recomputed_list.size,
          ranks_unverified: unverified_list.first(LIST_LIMIT), ranks_unverified_count: unverified_list.size }
      end

      private

      attr_reader :source_path, :phase5_path

      def staged
        @staged ||= MODELS.to_h { |kind, model| [kind, model.constantize.where(phase_file_path: source_path).order(:import_key).to_a] }
      end

      def nothing_staged? = staged.values.all?(&:empty?)
      def meta = @meta ||= RankNotes.read_meta(phase5_path)
      def stored = @stored ||= RankNotes.new(meta[RankNotes::META_KEY])

      def guard
        @guard ||= RankGuard.new(staged:, overwrite: meta[DataFix::OverwriteMetadata::META_KEY],
                                 relay_overwrite: meta[DataFix::OverwriteMetadata::RELAY_META_KEY])
      end

      # The newest creation time of the staged rows of each kind: changes on every staging rebuild.
      def staging_token
        @staging_token ||= MODELS.values.map do |model|
          model.constantize.where(phase_file_path: source_path).maximum(:created_at)&.utc&.iso8601(6)
        end.join('|')
      end

      # The printed ranks stored by an earlier run of the same staging ({} otherwise).
      def stored_printed(kind)
        @fresh || stored.staging != staging_token ? {} : stored.printed(kind)
      end

      def plans
        @plans ||= staged.flat_map do |kind, rows|
          rows.group_by { |row| DataFix::SwimmerKey.program_key_of(row.import_key) }
              .map { |program_key, program_rows| plan_for(kind, program_key, program_rows) }
        end
      end

      def plan_for(kind, program_key, rows)
        printed_by_key = stored_printed(kind)
        printed = rows.index_with { |row| printed_by_key.fetch(row.import_key, row.rank).to_i }
        computed = Recompute::CompetitionRanking.for_rows(rows)
        consistent = rows.all? { |row| computed[row].zero? || printed[row] == computed[row] }
        missing = consistent || @international ? [] : guard.missing_ids(kind, rows)
        RankPlan.new(kind:, program_key:, rows:, printed:, computed:, status: status_of(consistent, missing), missing:)
      end

      def status_of(consistent, missing)
        return :consistent if consistent
        return :kept if @international

        missing.any? ? :unverified : :recomputed
      end

      # Writes the ranks that differ: one UPDATE per kind and rank value.
      def apply!
        now = Time.current
        plans.group_by(&:kind).each do |kind, kind_plans|
          kind_plans.flat_map(&:changes).group_by(&:first).each do |rank, pairs|
            MODELS[kind].constantize.where(id: pairs.map(&:last)).update_all(rank:, updated_at: now) # rubocop:disable Rails/SkipsModelValidations
          end
        end
      end

      # Replaces only '_meta.ranks' of the Phase 5 file, re-read right before the atomic write.
      def store_block!
        return unless File.exist?(phase5_path)

        payload = JSON.parse(File.read(phase5_path))
        return unless payload.is_a?(Hash)

        payload['_meta'] = (payload['_meta'].is_a?(Hash) ? payload['_meta'] : {}).merge(RankNotes::META_KEY => block)
        PhaseFileManager.new(phase5_path).write_payload!(payload)
      end

      def block
        { 'version' => RankNotes::VERSION, 'staging' => staging_token,
          'recomputed' => recomputed_list.first(LIST_LIMIT), 'recomputed_count' => recomputed_list.size,
          'unverified' => unverified_list.first(LIST_LIMIT), 'unverified_count' => unverified_list.size,
          'kept' => kept_list.first(LIST_LIMIT), 'kept_count' => kept_list.size,
          'programs' => programs_map, 'printed' => printed_map }
      end

      def programs_map
        plans.reject { |plan| plan.status == :consistent }.each_with_object({}) do |plan, map|
          entry = { 'status' => plan.status.to_s }
          entry['missing'] = plan.missing.size if plan.status == :unverified
          (map[plan.kind] ||= {})[plan.program_key] = entry
        end
      end

      def printed_map
        plans.select { |plan| plan.status == :recomputed }.each_with_object({}) do |plan, map|
          plan.mismatched_rows.each { |row| (map[plan.kind] ||= {})[row.import_key] = plan.printed[row] }
        end
      end

      def recomputed_list
        @recomputed_list ||= plans.select { |plan| plan.status == :recomputed }.map { |plan| plan.list_entry(ROWS_LIMIT) }
      end

      def kept_list
        @kept_list ||= plans.select { |plan| plan.status == :kept }.map { |plan| plan.list_entry(ROWS_LIMIT) }
      end

      def unverified_list
        @unverified_list ||= plans.select { |plan| plan.status == :unverified }.map do |plan|
          plan.list_entry(ROWS_LIMIT).merge('missing_count' => plan.missing.size, 'missing_ids' => plan.missing.first(MISSING_IDS_LIMIT))
        end
      end
    end
  end
end
