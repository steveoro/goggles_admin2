# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::CatchUp
  #
  # (0.20.53) The catch-up of a year pair (docs/plans/past-pair-catch-up-design.md): one operator press of the board
  # button brings the waiting sources of the pair's seasons other than the board's FIN season up to review, with the
  # planner's per-source rules (SeasonBoard::PrepareRules) and three of its own, per season (CatchUp::SeasonScan):
  # 1. read the result PDF of a meeting without results whose crawl holds none (PdfExtractJob, which then queues the
  #    prepare of its LT4 up to step 4; CatchUp::PdfPlacement places it on its meeting, by date then by a name word);
  # 2. prepare up to step 4 the sources holding results never prepared (or failed, or stopped as already imported,
  #    and changed since), stopping after Phase 1 for a meeting with results (a re-import, done by hand);
  # 3. stage (Phase 5) one source at a time, the one whose turn it is (the holder): the source holding Phase 5, else the
  #    oldest one at step 4 or beyond that waits for its staging (ready up to step 4), needs its matches refreshed or its
  #    phases rebuilt after a commit (PrepareRules.review_request), or is busy (its staging queued or running). The
  #    holder gets only its own request; when it is not free, nothing else is staged (the commit order stays oldest
  #    first). A source needing a decision of the operator does not hold the turn. While the board's FIN season has a
  #    row in progress (BOARD_PENDING_STATES: the staging tables' import keys carry no season, so a past source would
  #    block a current one) only a refresh of the matches runs (phases 2-3, no staging rows).
  # Never a commit nor a push; never a result-free file; held, busy, edited and recently run sources are skipped. Every
  # job runs at Scheduler::CATCH_UP_PRIORITY, behind everything else. #plan reads only; #call queues.
  #
  class CatchUp
    BOARD_PENDING_STATES = %i[results_ready in_review needs_review ready_to_commit].freeze
    PREPARE_UP_TO = 4
    DATE_PREFIX = /\A(\d{4}-\d{2}-\d{2})/

    # A source or a PDF of the pair (+path+: the source's review path or the PDF).
    Item = Data.define(:season_id, :path, :base, :date, :name)
    # The staging of the pass: the source and its PrepareRules::Request.
    Next = Data.define(:item, :request)
    # What one press plans (or, from #call, queued): PDF reads and prepares (Items, date order), the staging (Next or
    # nil), the source whose turn it is (Item or nil) and whether it holds Phase 5, the board rows in progress (0: no
    # wait), the counts, the skip reasons.
    Plan = Data.define(:pdfs, :prepares, :next_up, :holder, :holder_staged, :staging_wait, :counts, :skipped) do
      def queued? = pdfs.any? || prepares.any? || next_up.present?
    end

    # The date of a crawler base name ('YYYY-MM-DD-...'), or nil.
    def self.date_of(base)
      match = DATE_PREFIX.match(base.to_s)
      match && Date.iso8601(match[1])
    rescue Date::Error
      nil
    end

    # The readable name of a base: without its date prefix and '-res' suffix, underscores as spaces.
    def self.name_of(base) = base.to_s.sub(DATE_PREFIX, '').delete_prefix('-').delete_suffix('-res').tr('_', ' ').strip

    # Date order (undated last), then name.
    def self.sort_key(item) = [item.date || Date.new(9999, 12, 31), item.base]

    # The board season's state counts from its stored summary (Snapshot.read, any age; {} without one): a click or a
    # page never builds the board for a plan (the pass reads fresh counts: Snapshot.fetch).
    def self.stored_board_counts(board_season) = (board_season && Snapshot.read(board_season)&.state_counts) || {}

    # - seasons: the pair's seasons (GogglesDb::Season; the board season is left out here);
    # - board_season: the board's FIN season (its rows in progress hold the staging);
    # - indexes: { season_id => { disk:, db:, pipeline: } } (each built when missing);
    # - board_counts: the board season's state counts (Snapshot::Summary#state_counts), read from Snapshot.fetch when nil.
    def initialize(seasons:, board_season: Builder.latest_season, data_dir: DiskIndex.default_data_dir, indexes: {}, board_counts: nil)
      @board_season = board_season
      @board_counts = board_counts
      @seasons = Array(seasons).compact.uniq(&:id).reject { |season| board_season && season.id == board_season.id }
      @data_dir = Pathname.new(data_dir)
      @indexes = indexes
    end

    def plan
      @plan ||= build_plan
    end

    # Queues what the plan holds (the staging first, then the reads and prepares in date order). Returns the Plan of
    # what was queued (a refused one is skipped as :refused).
    def call = Queue.new(plan).call

    private

    def scans
      @scans ||= @seasons.map do |season|
        indexes = @indexes.fetch(season.id, {})
        SeasonScan.new(season_id: season.id, data_dir: @data_dir, disk: indexes[:disk], db: indexes[:db], pipeline: indexes[:pipeline])
      end
    end

    def build_plan
      @skipped = {}
      candidates = sorted_candidates
      prepares = candidates.select { |candidate| prepare?(candidate) }.map(&:item)
      pdfs = scans.flat_map { |scan| scan.pdf_items(@skipped) }.sort_by { |item| self.class.sort_key(item) }
      holder = turn_holder(candidates)
      wait = staging_wait
      Plan.new(pdfs:, prepares:, next_up: holder && next_up(holder, wait), holder: holder&.item, holder_staged: holder.present? && staged?(holder),
               staging_wait: wait, counts: counts(candidates, prepares, pdfs), skipped: @skipped)
    end

    # The waiting sources of the pair in date order (the already imported ones noted as skipped).
    def sorted_candidates
      scans.flat_map(&:candidates).sort_by { |candidate| self.class.sort_key(candidate.item) }.each do |candidate|
        @skipped[candidate.item.base] = :already_imported if candidate.facts.present? && candidate.facts.already_imported?
      end
    end

    # Rule 2: never prepared, or failed or stopped as already imported and changed since; not held, busy or edited.
    def prepare?(candidate)
      facts = candidate.facts
      return false unless candidate.source.phase.nil? || facts&.failed_but_changed? || facts&.imported_but_changed?

      free?(candidate)
    end

    # True when nothing holds the source back; else its skip reason is noted.
    def free?(candidate)
      reason = skip_reason(candidate)
      @skipped[candidate.item.base] = reason if reason
      reason.nil?
    end

    # +recent_ok+: the staging of a source ready up to step 4 follows its step-4 run at once (not a loop).
    def skip_reason(candidate, recent_ok: false)
      facts = candidate.facts
      return :held if facts&.held?
      return :busy if busy?(facts)
      return :prepare_failed if facts&.prepare_failed?
      return :recent_run if !recent_ok && PrepareRules.recently_run?(facts)

      :edited if PrepareRules.edited?(candidate.entry, facts)
    end

    def busy?(facts) = facts.present? && (facts.preparing? || facts.prepare_queued? || facts.leased?)

    def staged?(candidate) = candidate.source.phase.to_i >= 5

    # Rule 3: the source whose turn it is: the one holding Phase 5, else the oldest one at step 4 or beyond (nil: none).
    def turn_holder(candidates) = candidates.find { |candidate| staged?(candidate) } || candidates.find { |candidate| in_turn?(candidate) }

    # At step 4 or beyond, not a re-import, and waiting for its staging, for a refresh or a rebuild, or busy.
    def in_turn?(candidate)
      facts = candidate.facts
      return false if facts.nil? || facts.highest_phase.to_i < PREPARE_UP_TO || facts.already_imported?

      facts.awaiting_turn? || busy?(facts) || PrepareRules.review_request(facts).present?
    end

    # The request of the holder (nil: nothing now): its own review request, else (ready up to step 4) its staging;
    # while the board season has rows in progress, a refresh of its matches only.
    def next_up(holder, wait)
      request = holder_request(holder)
      return nil if request.nil? || (wait.positive? && request.mode != 'refresh_new_entities')

      free_turn?(holder, request) ? Next.new(item: holder.item, request:) : nil
    end

    def holder_request(holder)
      request = PrepareRules.review_request(holder.facts)
      return (request unless PrepareRules.no_op_rebuild?(request, holder.facts)) if request
      return nil if staged?(holder) || !holder.facts.awaiting_turn?

      PrepareRules::Request.new(mode: 'prepare', up_to: 5, phases: nil)
    end

    def free_turn?(holder, request)
      reason = skip_reason(holder, recent_ok: request.mode == 'prepare')
      @skipped[holder.item.base] = reason if reason
      reason.nil?
    end

    # Board rows of the board's FIN season in progress (their count; 0 without a board season or another season).
    def staging_wait
      return 0 if @board_season.nil? || @seasons.empty?

      state_counts = @board_counts || Snapshot.fetch(@board_season)&.state_counts || {}
      BOARD_PENDING_STATES.sum { |state| state_counts[state].to_i }
    end

    def counts(candidates, prepares, pdfs)
      facts = candidates.filter_map(&:facts)
      {
        to_prepare: prepares.size, pdfs: pdfs.size, ready_to_commit: facts.count(&:ready_to_commit?),
        needs_review: facts.count(&:plain_review?),
        awaiting_turn: facts.count(&:awaiting_turn?), collisions: facts.count(&:collision_wait?), already_imported: facts.count(&:already_imported?),
        needs_switch: scans.sum { |scan| scan.switches.size }
      }
    end
  end
end
