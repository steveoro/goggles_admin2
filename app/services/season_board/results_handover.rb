# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::ResultsHandover
  #
  # (0.20.9) A source with results replaces the structure-only review of the same meeting.
  #
  # A past meeting prepared from its header or its manifest (Data-Fix steps built on a result-free working copy, e.g.
  # "Ready to commit" with its structure only) keeps that review even after its results arrive: the board picks the
  # source in review first (PipelineIndex.active_source), and the steps read the working copy, never the LT2 again.
  # The results then sit on disk unused. They arrive as:
  # - another source with results of the same FIN id (:new_base): a meeting renamed on FIN ("3°" => "4°"), or the LT4
  #   extracted from the result PDF ('<pdf base>-lt4.json');
  # - the same base (:same_base): the crawl rewrote '<base>.json' with result rows while '<base>-lt4.json' is still
  #   the result-free working copy (newer LT2, LT4 without results);
  # - (0.20.31, :pdf_good) the LT4 of the result PDF, now read well, while the linked provider crawl that stood in for it
  #   is in review (DataFix::SourceChoice :pdf on the entry): the crawl itself stays, as the fallback; only its steps go.
  #
  # #call hands the meeting over to its results:
  # 1. DataFix::Pipeline#invalidate! of steps 1-5 of the review (the only path deleting phase files: '.orig' backups
  #    next to them, then the files and the data_import_* rows; refused while a job holds the build lease, and when a
  #    step was edited unless +force+);
  # 2. moves the result-free working copy, the '.orig' backups of the base and (:new_base) its result-free LT2 into
  #    'results.backup/<season>/handover-<UTC time>/' (Sources::Cleanup::Mover, never overwriting, listed in MOVES.txt);
  #    the LT2 with results of the :same_base case stays, the next prepare makes a new working copy from it;
  # 3. records the event 'board.results_handover', drops the board summary and pings the open boards.
  #
  # Callers: SeasonBoard::PipelinePlanner (automatic, origin :auto, never with edited steps: switches 'enabled' and
  # 'auto_prepare' on, row not held) and the board button "Switch to the results" (origin :manual, force: the edited
  # steps go to the backup folder too). Never a commit, a push, or a DB write other than the staging rows.
  #
  class ResultsHandover
    # +review+: the DiskIndex::Source in review; +results+: the source with results (the review itself for :same_base).
    Candidate = Data.define(:kind, :review, :results) do
      def same_base? = kind == :same_base
      # (0.20.31) The review is a provider crawl the PDF replaces: its file stays (the fallback), its steps go.
      def keeps_review? = kind == :pdf_good
    end

    # +status+: :done or :skipped; +reason+ (skipped): :nothing, :busy, :edited, :leased, :failed; +moves+: files
    # moved; +backup_dir+: the folder relative to the data root.
    Outcome = Data.define(:status, :reason, :moves, :backup_dir, :message) do
      def initialize(reason: nil, moves: 0, backup_dir: nil, message: nil, **) = super
      def done? = status == :done
    end

    BACKUP_PREFIX = 'handover-'
    EVENT_KIND = 'board.results_handover'

    # The protected names a handover moves (Sources::Cleanup::PROTECTED_NAMES; never a phase file nor a commit log).
    ALLOWED_PROTECTED = %i[lt4_working_copy backup_copy].freeze

    class << self
      # The Candidate of the DiskIndex::Entry +entry+, or nil: a review on a result-free working copy while results exist
      # for the same FIN id, the meeting without results in the DB and no SQL to push. +meeting+: anything answering
      # results_acquired, mir_count & mrr_count (a DbIndex::MeetingInfo, a board Row), or nil (no local meeting).
      def candidate(entry, meeting = nil, probe: SourceProbe.new)
        review = reviewable_source(entry, meeting)
        return nil unless review

        return Candidate.new(kind: :pdf_good, review:, results: entry.results_source) if pdf_turned_good?(entry, review)

        results = other_results(entry, review)
        return Candidate.new(kind: :new_base, review:, results:) if results && !review.results?
        return Candidate.new(kind: :same_base, review:, results: review) if newer_results_lt2?(review, probe)

        nil
      rescue StandardError => e
        Rails.logger.warn("[SeasonBoard::ResultsHandover] check failed for FIN #{entry&.fin_event_id}: #{e.class}: #{e.message}")
        nil
      end

      private

      # The source in review of the entry with a working copy, when the meeting has no results and no SQL waits; else nil.
      def reviewable_source(entry, meeting)
        review = entry&.review_source
        review if review&.lt4_path && meeting_without_results?(meeting) && !entry.sql_pending?
      end

      def meeting_without_results?(meeting)
        meeting.nil? || (!meeting.results_acquired && meeting.mir_count.to_i.zero? && meeting.mrr_count.to_i.zero?)
      end

      # (0.20.31) True when the review is a provider crawl and the source rule now chooses the result PDF (read well,
      # with a known error count: an LT4 without its extraction never switches a crawl in review by itself).
      def pdf_turned_good?(entry, review)
        chosen = entry.source_choice&.pdf? && entry.source_choice.pdf_checked && entry.results_source
        review.provider_crawl? && chosen.present? && chosen.base != review.base
      end

      # The newest other source with results (not in review itself), or nil.
      def other_results(entry, review)
        entry.sources.select { |src| src.base != review.base && src.results? && src.files? && !src.in_review? }.max_by { |src| src.mtime.to_f }
      end

      # True when the LT2 of the review carries results, is newer than the working copy, and the working copy has none.
      def newer_results_lt2?(review, probe)
        return false unless review.results? && review.lt2_path && review.lt2_path != review.lt4_path
        return false unless File.mtime(review.lt2_path) > File.mtime(review.lt4_path) + PipelineIndex::FRESH_TOLERANCE

        !probe.call(review.lt4_path, full: true)[:has_results]
      end
    end

    # - season_id: the board season; data_dir: the crawler data root (default: DiskIndex.default_data_dir).
    def initialize(season_id:, data_dir: nil, now: Time.current)
      @season_id = season_id
      @data_dir = data_dir || DiskIndex.default_data_dir
      @now = now
    end

    # Hands the +row+ (a board Row) over to its results (see the class notes). +origin+: :auto or :manual;
    # +force+: also when steps were edited. Never raises (a failure is Outcome reason :failed).
    def call(row, origin:, user_id: nil, force: false)
      candidate = self.class.candidate(row.disk_entry, row)
      return skipped(:nothing) unless candidate
      return skipped(:busy) if row.busy? || row.locked?

      invalidated = invalidate(candidate, origin:, user_id:, force:)
      return skipped(invalidated) if invalidated.is_a?(Symbol)

      hand_over(row, candidate, invalidated, origin:, user_id:)
    rescue StandardError => e
      Rails.logger.error("[SeasonBoard::ResultsHandover] FIN #{row.fin_event_id}: #{e.class}: #{e.message}")
      skipped(:failed, message: "#{e.class}: #{e.message}")
    end

    private

    # Steps 1-5 of the review invalidated (the Hash of DataFix::Pipeline#invalidate!), else the skip reason (:edited,
    # :leased).
    def invalidate(candidate, origin:, user_id:, force:)
      pipeline = DataFix::Pipeline.for(candidate.review.lt4_path, progress: Import::Progress::Null.new,
                                                                  actor: origin == :auto ? :auto : :operator, user_id:)
      return :edited if !force && pipeline.any_edited?

      result = pipeline.invalidate!(phases: DataFix::Pipeline::PHASES, reason: :results_arrived, force:)
      return result[:leased] ? :leased : :edited if result[:refused]

      result
    end

    # Moves the files of the invalidated review (+invalidated+: the result of DataFix::Pipeline#invalidate!) and records it.
    def hand_over(row, candidate, invalidated, origin:, user_id:)
      outcomes = files_to_move(candidate).map { |path| mover.to_backup(path) }
      outcome = Outcome.new(status: :done, moves: outcomes.count(&:done?), backup_dir: run_folder.relative)
      Ops.record_event!(
        kind: EVENT_KIND, actor: origin == :auto ? 'job' : 'operator', season_id: @season_id, subject_type: 'fin_event',
        subject_key: row.fin_event_id, data: event_data(row, candidate, outcome, invalidated, outcomes).merge('origin' => origin.to_s, 'user_id' => user_id),
        link_path: Rails.application.routes.url_helpers.season_board_path(row: row.fin_event_id)
      )
      Snapshot.invalidate!(@season_id)
      Notifier.ping
      outcome
    end

    # The working copy, every '.orig' backup of the base (working copy and steps) and, for :new_base, the result-free
    # LT2 (never the LT2 with results).
    def files_to_move(candidate)
      review = candidate.review
      stem = review.lt4_path.delete_suffix('.json')
      backups = Dir.glob("#{glob_escape(stem)}{,-phase[0-9]}.{orig,orig-[0-9]*}.json")
      return backups.select { |path| File.file?(path) } if candidate.keeps_review?

      lt2 = (review.lt2_path if !candidate.same_base? && review.lt2_path && review.lt2_path != review.lt4_path)
      [review.lt4_path, *backups, lt2].compact.select { |path| File.file?(path) }
    end

    def glob_escape(path) = path.gsub(/[\\*?\[\]{}]/) { |char| "\\#{char}" }

    def event_data(row, candidate, outcome, invalidated, outcomes)
      {
        'kind' => candidate.kind.to_s, 'name' => row.name, 'review' => File.basename(candidate.review.lt4_path.to_s),
        'results' => File.basename(candidate.results.review_path.to_s), 'phase_files' => invalidated[:phase_files].size,
        'staging_rows' => invalidated[:deleted_temp_rows], 'moves' => outcome.moves, 'backup_dir' => outcome.backup_dir,
        'not_moved' => outcomes.select(&:skipped?).map { |item| [File.basename(item.from.to_s), item.reason.to_s] }
      }
    end

    def skipped(reason, message: nil) = Outcome.new(status: :skipped, reason:, message:)

    def guard
      @guard ||= Sources::FileGuard.new(root: @data_dir)
    end

    def run_folder
      @run_folder ||= Sources::Cleanup::RunFolder.new(root: guard.root, season_id: @season_id, now: @now, prefix: BACKUP_PREFIX)
    end

    def mover
      @mover ||= Sources::Cleanup::Mover.new(guard:, run_folder:, allowed_protected: ALLOWED_PROTECTED)
    end
  end
end
