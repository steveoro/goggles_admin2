# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PipelinePlanner
  #
  # State-driven automation of the Season board (phase 10), the sibling of CrawlPlanner: one pass reads the board
  # (a full Builder build, stored as the board summary, with the ops pipeline facts of each row) and queues, through
  # SeasonBoard::Scheduler, what each row needs next. A lost link in the chain is picked up by the next pass
  # (PipelinePlannerJob: after every crawl, extraction, successful prepare and watcher check, plus every 15 minutes).
  #
  # Scope: the board season only (SeasonBoard::Builder.latest_season, the season the board shows by default), FIN
  # rows only (unmatched sources wait for phase 15). It never queues anything that commits or pushes.
  #
  # == Rules (row state => job), each checked against the switches (DataFix::Automation) before the enqueue
  # - :results_ready                         => DataFixPrepareJob(up_to: 5)          [auto_prepare]
  # - :structure_ready, :crawled_no_manifest => DataFixPrepareJob(up_to: 1)          [auto_prepare]
  # - :needs_review / :ready_to_commit with new entities and a newer db generation
  #                                          => DataFixPrepareJob(refresh_new_entities) [auto_prepare]
  # - :needs_review / :ready_to_commit with stale or outdated verdicts
  #                                          => DataFixPrepareJob(rebuild_stale)     [auto_prepare]
  # - phase 5 blocked by an import_key collision whose other source has been committed since
  #                                          => DataFixPrepareJob(rebuild_stale, phases: [5]) [auto_prepare]
  # - a failed source whose file changed since the failure => DataFixPrepareJob(up_to: 5) [auto_prepare]
  # - :manifest_pending                      => ManifestExtractJob (origin :auto)    [auto_extract]
  #   (engine preflight once per pass; at most MAX_EXTRACT_ATTEMPTS unsuccessful automatic attempts per PDF: every
  #   automatic run not ended 'done' counts, i.e. failed, refused, and queued/running ones left stale by a dead worker;
  #   the last attempt at least MIN_EXTRACT_INTERVAL ago)
  # - P11b, first in the pass: a result PDF of a row without any other results source
  #                                          => PdfExtractJob (origin auto)           [auto_pdf_extract, OFF by default]
  #   (SeasonBoard::PdfExtractPlanner: its rules, budget and memory); a row queued for it is neither prepared nor
  #   extracted otherwise in the same pass (its files are about to change)
  # - :prepare_failed (source unchanged), :in_review, :sql_pending, done/cancelled/unlinked rows => nothing.
  #
  # Skipped always: busy rows (crawl/extraction/prepare queued or running), held rows (pipeline_sources.auto_prepare
  # false), a prepare run of the source finished less than REQUEUE_AFTER ago (REFUSED_REQUEUE_AFTER for a refused
  # one), and ANY source holding an edited phase (checked on the phase files themselves: the operator opts in with
  # the row's "Prepare" button). A plain rebuild_stale asked only by outdated verdicts (no stale phase) is skipped
  # (:unchanged_since_run) when the last prepare run ended 'done' after the newest file of the source: such a prepare
  # would build nothing, so it can never loop; verdicts of an older checker version are the exception (one prepare
  # stores them with the current version). At most MAX_PREPARES_PER_PASS prepares and MAX_EXTRACTIONS_PER_PASS
  # extractions are queued per pass.
  #
  # Fail closed: a switch that cannot be read is off (DataFix::Automation); when the ops facts of the build could not
  # be read (PipelineIndex#read_error?) no prepare is queued in that pass; an unreadable attempt count gives up, an
  # unreadable last-attempt time counts as recent; an unreadable edit check counts as edited.
  #
  class PipelinePlanner # rubocop:disable Metrics/ClassLength
    MAX_PREPARES_PER_PASS = 5
    MAX_EXTRACTIONS_PER_PASS = 3
    MAX_EXTRACT_ATTEMPTS = 3
    MIN_EXTRACT_INTERVAL = 20.hours
    REQUEUE_AFTER = 10.minutes
    # Error prefix of an automatic extract run refused because a switch was off or unreadable (ManifestExtractJob):
    # it never reached the engine, so it is not an attempt.
    SWITCH_REFUSAL = 'automation_paused'
    REFUSED_REQUEUE_AFTER = 1.hour

    # What one pass queued (FIN event ids) and why rows were skipped (FIN id => reason Symbol); +pdf_extractions+: the
    # FIN ids of the rows whose result PDF was queued (P11b, optional, default []); +handovers+: the FIN ids of the rows
    # handed over to their results first (0.20.9, SeasonBoard::ResultsHandover, optional, default []).
    Plan = Data.define(:prepares, :extractions, :skipped, :pdf_extractions, :handovers) do
      def initialize(pdf_extractions: [], handovers: [], **) = super

      def self.empty = new(prepares: [], extractions: [], skipped: {})
      def queued? = prepares.any? || extractions.any? || pdf_extractions.any?
    end

    # A prepare request for a row.
    Request = Data.define(:mode, :up_to, :phases)

    # == Params
    # - season: the board season (default: SeasonBoard::Builder.latest_season);
    # - builder: object responding to #call with a Builder::Result (default: a Builder for the season);
    # - activity_log: SeasonBoard::ActivityLog;
    # - extract_preflight: callable returning nil (engine ready) or an error Symbol (default: the
    #   PdfManifests::Extraction preflight, as ManifestExtractJob runs it).
    def initialize(season: Builder.latest_season, builder: nil, activity_log: nil, extract_preflight: nil)
      @season = season
      @builder = builder
      @activity_log = activity_log || ActivityLog.new
      @extract_preflight = extract_preflight
    end

    # Returns the Plan of the pass (empty when the master switch is off or there is no season).
    def call
      return Plan.empty if @season.nil? || !DataFix::Automation.enabled?

      @skipped = {}
      all_rows = Snapshot.build!(@season, builder:).rows
      handovers = hand_over_results(all_rows)
      all_rows = Snapshot.build!(@season, builder: builder.reload!).rows if handovers.any?
      pdf_extractions = plan_pdf_extractions(all_rows)
      rows = all_rows.reject { |row| pdf_extractions.include?(row.fin_event_id) }
      prepares = DataFix::Automation.enabled?(:auto_prepare) && pipeline_facts_readable? ? plan_prepares(rows) : []
      extractions = DataFix::Automation.enabled?(:auto_extract) ? plan_extractions(rows) : []
      Plan.new(prepares:, extractions:, skipped: @skipped, pdf_extractions:, handovers:)
    end

    # True when MAX_EXTRACT_ATTEMPTS automatic extractions of the PDF were unsuccessful (read by the "gave up" inbox
    # item too). An unreadable count gives up (fail closed).
    def self.extraction_gave_up?(pdf_path)
      count = unsuccessful_extractions(pdf_path)
      count.nil? || count >= MAX_EXTRACT_ATTEMPTS
    end

    # Number of unsuccessful automatic extraction runs of the PDF (by basename): every automatic run not ended 'done'
    # (failed, refused for any reason but a switch off, or queued/running and stale: orphaned by a restart or a killed
    # worker). Nil when unreadable.
    def self.unsuccessful_extractions(pdf_path, now: Time.current)
      Ops.safely(nil) do
        next nil unless Ops.available?

        runs = Ops::PipelineRun.where(kind: 'extract', subject_key: File.basename(pdf_path.to_s), origin: 'auto').where.not(status: 'done')
        runs.to_a.count { |run| run.pending? ? run.stale?(now:) : !switch_refusal?(run) }
      end
    end

    # A run refused because the automation switch was off or unreadable (never reached the engine).
    def self.switch_refusal?(run)
      run.status == 'refused' && run.error.to_s.start_with?("#{SWITCH_REFUSAL}:")
    end

    # The prepare request for a board row, or nil (public for the specs and the board).
    def prepare_request(row)
      pipeline = row.pipeline
      return skip(row, crawl_refusal(row)) if crawl_refusal(row)
      return skip(row, :held) if pipeline&.held?
      return skip(row, :recent_run) if recently_run?(pipeline)

      request = request_for(row, pipeline)
      return nil unless request
      return skip(row, :unchanged_since_run) if no_op_rebuild?(request, pipeline)
      return skip(row, :edited) if edited?(row, pipeline)

      request
    end

    private

    def builder
      @builder ||= Builder.new(season: @season, activity_log: @activity_log)
    end

    # False when the ops pipeline facts of the build could not be read (no prepare is queued in that pass).
    def pipeline_facts_readable?
      index = builder.respond_to?(:pipeline_index) ? builder.pipeline_index : nil
      return true unless index&.read_error?

      Rails.logger.warn('[SeasonBoard::PipelinePlanner] ops pipeline facts unreadable: no prepare queued in this pass')
      false
    end

    def skip(row, reason)
      @skipped[row.fin_event_id] = reason if @skipped && row.fin_event_id
      nil
    end

    # == Results handovers (0.20.9)

    # Hands each row flagged :results_arrived over to its results (SeasonBoard::ResultsHandover, origin :auto) before
    # the prepares, so the same pass queues the prepare of the results source. Never with the switch 'auto_prepare' off,
    # unreadable ops facts, a busy, locked or held row, or edited steps (those wait for the board button). Returns the
    # FIN ids handed over.
    def hand_over_results(rows)
      return [] unless DataFix::Automation.enabled?(:auto_prepare) && pipeline_facts_readable?

      handover = ResultsHandover.new(season_id: @season.id, data_dir: builder.data_dir)
      rows.select { |row| handover_candidate?(row) }.select do |row|
        next skip(row, crawl_refusal(row)) if crawl_refusal(row)

        outcome = handover.call(row, origin: :auto)
        skip(row, :"handover_#{outcome.reason}") unless outcome.done?
        outcome.done?
      end.map(&:fin_event_id)
    end

    # The reason code (Symbol) when the source the row would prepare is a provider crawl not prepared by itself: first
    # :crawl_fallback_off (0.20.30, the opt-in switch), then the source rule's (0.20.31, #crawl_not_chosen); else nil.
    def crawl_refusal(row)
      return :crawl_fallback_off if crawl_fallback_off?(row)

      crawl_not_chosen(row)
    end

    # (0.20.30) True when the source the row would prepare (its results source for a row with results ready or arrived,
    # else its source in review) is a provider crawl (FICR, Go&Swim) and the opt-in switch 'auto_crawl_fallback' is off.
    def crawl_fallback_off?(row)
      source_to_prepare(row)&.provider_crawl? == true && !DataFix::Automation.enabled?(:auto_crawl_fallback)
    end

    # (0.20.31) The reason code (Symbol) when the source the row would prepare is a provider crawl the source rule does
    # not choose (DataFix::SourceChoice, set on the entry by the Builder: :pdf_unread, :crawl_unverified, :pdf_ok; or
    # :crawl_not_chosen for an entry the rule does not cover, holding a FIN results crawl), else nil.
    def crawl_not_chosen(row)
      return unless source_to_prepare(row)&.provider_crawl?

      choice = row.disk_entry&.source_choice
      choice&.crawl? ? nil : choice&.reason || :crawl_not_chosen
    end

    # The source the row would prepare: its results source for a row with results ready or arrived (or, 0.20.31, a
    # result PDF read well replacing the crawl in review), else its source in review.
    def source_to_prepare(row)
      entry = row.disk_entry
      results = row.state == :results_ready || row.flag?(:results_arrived) || row.flag?(:pdf_turned_good)
      results ? entry&.results_source : entry&.review_source
    end

    def handover_candidate?(row)
      (row.flag?(:results_arrived) || row.flag?(:pdf_turned_good)) && !row.busy? && !row.locked? && !row.pipeline&.held?
    end

    # == Prepares

    def plan_prepares(rows)
      queued = []
      rows.each do |row|
        break if queued.size >= MAX_PREPARES_PER_PASS
        next if row.fin_event_id.blank? || row.busy?

        request = prepare_request(row)
        queued << row.fin_event_id if request && enqueue_prepare(row, request)
      end
      queued
    end

    def request_for(row, pipeline)
      case row.state
      when :results_ready then Request.new(mode: 'prepare', up_to: 5, phases: nil)
      when :structure_ready, :crawled_no_manifest then Request.new(mode: 'prepare', up_to: 1, phases: nil)
      when :needs_review, :ready_to_commit then review_request(pipeline)
      when :in_review then pipeline&.failed_but_changed? ? Request.new(mode: 'prepare', up_to: 5, phases: nil) : nil
      end
    end

    def review_request(pipeline)
      return nil unless pipeline
      return Request.new(mode: 'refresh_new_entities', up_to: 5, phases: nil) if pipeline.db_behind?
      return Request.new(mode: 'rebuild_stale', up_to: 5, phases: nil) if pipeline.stale_phases.any? || !pipeline.fresh?
      return Request.new(mode: 'rebuild_stale', up_to: 5, phases: [5]) if collision_cleared?(pipeline)

      nil
    end

    # A plain rebuild_stale (all phases, no stale verdict: only outdated ones) of a source whose last prepare run ended
    # 'done' after its newest file: nothing changed since that run, so the same prepare would build nothing again.
    # Never for verdicts of an older checker version (PipelineIndex::Facts#verdict_version_behind?, 0.10.111): the
    # prepare recomputes them (and rebuilds the phases they now find stale) with the current version, once.
    def no_op_rebuild?(request, pipeline)
      return false unless plain_rebuild?(request, pipeline) && !pipeline.verdict_version_behind?

      run = pipeline.last_run
      return false unless run&.status == 'done' && run.finished_at.present?

      pipeline.newest_file_at.nil? || run.finished_at >= pipeline.newest_file_at
    end

    # A rebuild_stale of all the phases asked only by outdated verdicts (no stale verdict stored).
    def plain_rebuild?(request, pipeline)
      request.mode == 'rebuild_stale' && request.phases.nil? && pipeline.stale_phases.empty?
    end

    # A prepare run of the source ended (or was queued) less than REQUEUE_AFTER ago (REFUSED_REQUEUE_AFTER when
    # refused): the next pass decides (no loop on the same source).
    def recently_run?(pipeline)
      run = pipeline&.last_run
      return false unless run

      at = run.finished_at || run.updated_at || run.created_at
      window = run.status == 'refused' ? REFUSED_REQUEUE_AFTER : REQUEUE_AFTER
      at.present? && at > window.ago
    end

    # True when the phase files of the row's source hold operator edits (adopted pre-existing files included).
    # Read from the files themselves (the ops mirror can lag); an unreadable source counts as edited. The pipeline is
    # built on the working copy (PipelineIndex.working_copy: never the LT2 stored by a prepare that never started, whose
    # '<base>-phaseN.json' names would miss the '<base>-lt4-phaseN.json' files and read as edited).
    def edited?(row, pipeline)
      return true if pipeline&.edited_recorded?

      source = PipelineIndex.active_source(row.disk_entry)
      return false if source.nil? || source.phase_paths.blank?

      files_edited?(source, PipelineIndex.working_copy(pipeline&.source_path, source) || source.review_path)
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PipelinePlanner] edit check failed for FIN #{row.fin_event_id}: #{e.class}: #{e.message}")
      true
    end

    # True when the phase files at +path+ hold edits, or are not the ones the board found (named differently).
    def files_edited?(source, path)
      data_fix = DataFix::Pipeline.for(path, progress: Import::Progress::Null.new, actor: :auto)
      return true unless source.phase_paths.values.map(&:to_s).sort == present_phase_paths(data_fix)

      data_fix.any_edited?
    end

    def present_phase_paths(data_fix)
      DataFix::Pipeline::PHASES.map { |phase| data_fix.phase_path(phase).to_s }.select { |path| File.exist?(path) }.sort
    end

    # Phase 5 is blocked by import_key collisions whose other sources were committed after the verdict.
    def collision_cleared?(pipeline)
      bases = Array(pipeline.collision_bases)
      return false if bases.empty?

      Ops.safely(false) do
        verdict = Ops::PhaseVerdict.find_by(pipeline_source_id: pipeline.source_id, phase: 5)
        next false unless verdict&.checked_at

        Ops::CommitReport.where(source_base: bases, status: Ops::CommitReport::COMMITTED_STATUSES)
                         .exists?(['finished_at > ?', verdict.checked_at])
      end
    end

    def enqueue_prepare(row, request)
      Scheduler.prepare!(season_id: @season.id, source_path: row.next_action.params[:file_path], origin: :auto, fin_event_id: row.fin_event_id,
                         up_to: request.up_to, mode: request.mode, phases: request.phases).present?
    rescue StandardError => e
      Rails.logger.error("[SeasonBoard::PipelinePlanner] prepare enqueue failed for FIN #{row.fin_event_id}: #{e.class}: #{e.message}")
      false
    end

    # == Result PDFs (P11b)

    # FIN ids of the rows whose result PDF was queued (SeasonBoard::PdfExtractPlanner), [] with the switch off. Never
    # raises (a failure only skips the step in this pass).
    def plan_pdf_extractions(rows)
      return [] unless DataFix::Automation.enabled?(:auto_pdf_extract)

      data_dir = builder.respond_to?(:data_dir) ? builder.data_dir : DiskIndex.default_data_dir
      PdfExtractPlanner.new(season: @season, data_dir:).call(rows)
    rescue StandardError => e
      Rails.logger.error("[SeasonBoard::PipelinePlanner] result PDF step failed: #{e.class}: #{e.message}")
      []
    end

    # == Extractions

    def plan_extractions(rows)
      candidates = rows.select { |row| extract_candidate?(row) }
      return [] if candidates.empty?

      error = preflight_error
      if error
        candidates.each { |row| skip(row, :engine_unavailable) }
        return []
      end

      candidates.first(MAX_EXTRACTIONS_PER_PASS).select { |row| enqueue_extract(row) }.map(&:fin_event_id)
    end

    def extract_candidate?(row)
      pdf_path = row.next_action&.params&.dig(:pdf_path)
      return false unless row.state == :manifest_pending && row.fin_event_id.present? && !row.busy? && pdf_path.present?

      reason = extract_skip_reason(row, pdf_path)
      skip(row, reason) if reason
      reason.nil?
    end

    def extract_skip_reason(row, pdf_path)
      if self.class.extraction_gave_up?(pdf_path) then :extraction_gave_up
      elsif recently_extracted?(row, pdf_path) then :recent_extraction
      end
    end

    # Last attempt (manual or automatic, ActivityLog) or automatic run of the PDF less than MIN_EXTRACT_INTERVAL ago.
    # Unreadable: true (fail closed). (P11b: an automatic result-PDF extraction of the row, 'pdf' marker, is no manifest
    # attempt: it only blocks while busy.)
    def recently_extracted?(row, pdf_path)
      logged = @activity_log.entry(row.fin_event_id, :extract)
      last_logged = logged.last_timestamp unless logged.nil? || logged.pdf_extraction?
      last_run = Ops::PipelineRun.where(kind: 'extract', subject_key: File.basename(pdf_path.to_s)).maximum(:created_at)
      [last_logged, last_run].compact.any? { |time| time > MIN_EXTRACT_INTERVAL.ago }
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PipelinePlanner] last extraction of #{File.basename(pdf_path.to_s)} unreadable: #{e.class}")
      true
    end

    # The engine preflight, once per pass (nil when ready).
    def preflight_error
      return @preflight_error if defined?(@preflight_error)

      @preflight_error = (@extract_preflight || default_preflight).call
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PipelinePlanner] extraction preflight failed: #{e.class}: #{e.message}")
      @preflight_error = :engine_unavailable
    end

    def default_preflight
      -> { PdfManifests::Extraction.preflight_error }
    end

    def enqueue_extract(row)
      Scheduler.extract!(season_id: @season.id, fin_event_id: row.fin_event_id, origin: :auto, pdf_path: row.next_action.params[:pdf_path])
    rescue StandardError => e
      Rails.logger.error("[SeasonBoard::PipelinePlanner] extract enqueue failed for FIN #{row.fin_event_id}: #{e.class}: #{e.message}")
      false
    end
  end
end
