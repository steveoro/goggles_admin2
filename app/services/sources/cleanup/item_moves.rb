# frozen_string_literal: true

module Sources
  module Cleanup
    #
    # = Sources::Cleanup::ItemMoves
    #
    # The moves of one Sources::Cleanup::Plan::Item, rule by rule, for Sources::Cleanup::Apply (which has already run
    # the Safety checks of the item again). Every move goes through Sources::Cleanup::Mover into one run folder.
    #
    class ItemMoves
      def initialize(guard:, run_folder:, season_id:)
        @guard = guard
        @data_root = guard.root
        @season_id = season_id
        @mover = Mover.new(guard:, run_folder:)
        @leftover_mover = Mover.new(guard:, run_folder:, allowed_protected: Plan::LEFTOVER_PROTECTED)
      end

      # The Mover::Outcome list of the item's moves (main file first).
      def call(item)
        case item.rule
        when :result_free_source then [@mover.to_backup(item.path)]
        when :pending_manifest then @mover.archive_manifest(item.path)
        when :duplicate_pdf then duplicate_pdf(item)
        when :duplicate_manifest then duplicate_manifest(item)
        when :committed_leftover then [@leftover_mover.call(item.path, dir: season_dir('results.done'), duplicate_origin: 'results.new')]
        when :committed_pdf then committed_pdf(item)
        when :duplicate_archived_pdf then backup_pdf(item)
        else [@mover.call(item.path, dir: season_dir('calendar.done'), duplicate_origin: 'calendar.new')]
        end
      end

      private

      def season_dir(folder) = @data_root.join(folder, @season_id.to_s)

      # The duplicate PDF, then its '.txt' / '.log' (a sibling the Mover refuses is skipped and reported, the PDF has gone
      # already), then the ledger of the folder learns the name as an alias of the copy kept.
      def duplicate_pdf(item)
        outcome = @mover.to_backup(item.path, subfolder: PDFS_BACKUP_SUBFOLDER)
        return [outcome] unless outcome.done?

        outcomes = [outcome] + item.companions.map { |relative| @mover.to_backup(@data_root.join(relative), subfolder: PDFS_BACKUP_SUBFOLDER) }
        PdfLedger.new(File.dirname(item.path)).alias!(kept: item.keep, moved: File.basename(item.path))
        outcomes
      end

      # Rule (h): the PDF, then its '.txt' / '.log', to 'pdfs.done/<season>' (an identical copy there: duplicates folder).
      def committed_pdf(item)
        outcome = @mover.call(item.path, dir: season_dir('pdfs.done'), duplicate_origin: 'pdfs')
        return [outcome] unless outcome.done?

        [outcome] + item.companions.map { |relative| @mover.call(@data_root.join(relative), dir: season_dir('pdfs.done'), duplicate_origin: 'pdfs') }
      end

      # Rule (i): the PDF and its siblings to '<run backup folder>/pdfs/' (the crawler's ledger is left alone).
      def backup_pdf(item)
        outcome = @mover.to_backup(item.path, subfolder: PDFS_BACKUP_SUBFOLDER)
        return [outcome] unless outcome.done?

        [outcome] + item.companions.map { |relative| @mover.to_backup(@data_root.join(relative), subfolder: PDFS_BACKUP_SUBFOLDER) }
      end

      # Rule (f): the manifest and its '.txt' to '<run backup folder>/duplicates/manifests/'.
      def duplicate_manifest(item)
        subfolder = "#{DUPLICATES_FOLDER}/manifests"
        outcome = @mover.to_backup(item.path, subfolder:)
        return [outcome] unless outcome.done? && item.companion

        [outcome, @mover.to_backup(@data_root.join(item.companion), subfolder:)]
      end
    end
  end
end
