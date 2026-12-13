# frozen_string_literal: true

module SeasonBoard
  #
  # = SeasonBoard::PdfExtractPlanner
  #
  # P11b: the automatic extraction of the result PDFs of the board season ('pdfs/<season>/*.pdf', the Sources PDFs tab)
  # with the profile engine, behind its own switch 'automation.auto_pdf_extract' (DataFix::Automation, OFF by default).
  # A step of SeasonBoard::PipelinePlanner's pass, run before its prepares on the rows the pass built: it queues, through
  # SeasonBoard::Scheduler.pdf_extract! (the only automatic enqueue point of PdfExtractJob), the PDFs worth extracting,
  # oldest file first (mtime), never more than MAX_OUTSTANDING automatic extractions queued or running. Once extracted,
  # the LT4 is a results source of the row ('Results ready'): the next pass prepares it (switch 'auto_prepare').
  #
  # == Rules, in order (the first one failing is the PDF's skip reason; the cheap ones first)
  # 1. the file rules of PdfExtractPlanner::PdfFolder: :lt4_exists, :legacy_output, :duplicate, :pending, :settled;
  # 2. :unlinked: PdfResults::SourceLink (the link the extraction writes into the LT4) names no FIN event of a board row
  #    (the board ties every file to its row by that FIN id): never extracted automatically;
  # 3. the row rules of PdfExtractPlanner::RowRules: :results_in_db, :results_on_disk, :row_state, :busy,
  #    :results_archived (no other results source for the meeting, and a row the chain can take on by itself);
  # 4. :budget: MAX_OUTSTANDING automatic extractions (PdfResults::ScanState pending, origin 'auto') are queued or running;
  # 5. PdfExtractPlanner::Detection: :no_profile, :unreadable, :detection_deferred (a layout profile must read it);
  # 6. :refused: the Scheduler refused it (busy meanwhile).
  #
  # An extraction by an older version of its layout profile (PdfFolder#outdated_extraction: a profile fixed since) is
  # extracted again, forced and with rebuild (PdfExtractJob: then DataFix::PdfRebuild), under the same rules and budget
  # (the file and row rules adapted, see PdfFolder and RowRules; no detection: the profile is known), when no Data-Fix
  # step of its source holds edits; else :profile_outdated_edited (the operator decides: Inbox::Sources::PdfProfileOutdated).
  #
  # FOR_GOOD reasons are written once per PDF content to the event log ('board.pdf_extract_skipped',
  # PdfExtractPlanner::Memory); the others are normal or transient (Rails log only). A queued PDF gets its activity log
  # entry (its row's FIN id, kind :extract, origin :auto) from the Scheduler and the event 'board.pdf_extract_queued'.
  #
  # Dry run (+dry_run: true+): the same verdicts with nothing queued, remembered or recorded (the detections still run,
  # read-only, unless +detect: false+); a PDF that would be queued has reason nil.
  #
  class PdfExtractPlanner
    MAX_OUTSTANDING = 2
    MAX_DETECTIONS_PER_PASS = 2
    DETECTION_RETRY_AFTER = 1.day
    FOR_GOOD = %i[duplicate settled unlinked no_profile unreadable].freeze
    QUEUED_EVENT = 'board.pdf_extract_queued'
    SKIP_EVENT = 'board.pdf_extract_skipped'

    # The outcome of one PDF in a pass: +reason+ nil when queued (or, dry run, when it would be).
    Verdict = Data.define(:pdf_path, :fin_event_id, :reason, :detail) do
      def initialize(fin_event_id: nil, reason: nil, detail: {}, **) = super

      def name = File.basename(pdf_path.to_s)
      def queued? = reason.nil?
      def for_good? = FOR_GOOD.include?(reason)
    end

    # - season: the board season; data_dir: its 'crawler/data' folder (the board build's);
    # - detector: callable(pdf_path) => profile id or nil (see PdfExtractPlanner::Detection);
    # - dry_run / detect: see the class notes.
    def initialize(season:, data_dir: DiskIndex.default_data_dir, detector: nil, dry_run: false, detect: true)
      @season = season
      @data_dir = Pathname.new(data_dir)
      @detector = detector
      @dry_run = dry_run
      @detect = detect
    end

    # Plans the pass on the board +rows+ (SeasonBoard::Row). Returns the FIN ids queued ([] with the switch off).
    def call(rows)
      return [] unless @season && DataFix::Automation.enabled?(:auto_pdf_extract)

      verdicts = evaluate(rows)
      log_pass(verdicts)
      verdicts.select(&:queued?).map(&:fin_event_id)
    end

    # The Verdict of every PDF of the season folder (oldest first), queuing the qualifying ones unless dry_run. Never
    # checks the switch (#call does).
    def evaluate(rows)
      start_pass(rows)
      pdfs = folder.paths
      states = pdfs.index_with { |path| PdfResults::ScanState.read(path) }
      @budget = MAX_OUTSTANDING - states.values.count { |state| state&.pending? && state.auto? }
      pdfs.map { |path| verdict_for(path, states[path]).tap { |verdict| note_for_good(verdict) } }
    end

    private

    def start_pass(rows)
      @rows = rows.select(&:fin_event_id).uniq(&:fin_event_id).index_by(&:fin_event_id)
      @queued_fins = Set.new
      @memories = {}
      @detection = Detection.new(detector: @detector, remember: !@dry_run, enabled: @detect)
    end

    def folder = @folder ||= PdfFolder.new(data_dir: @data_dir, season_id: @season.id)

    def verdict_for(path, state)
      outdated = folder.outdated_extraction(path)
      reason = folder.reason(path, state, outdated:)
      return Verdict.new(pdf_path: path.to_s, reason:, detail: { 'outcome' => state&.outcome }.compact) if reason

      fin_id = fin_event_id_of(path)
      row = fin_id && @rows[fin_id]
      return Verdict.new(pdf_path: path.to_s, fin_event_id: fin_id, reason: :unlinked) unless row

      row_verdict(path, row, outdated)
    end

    # The FIN event id of the link the extraction would write (PdfResults::SourceLink), or nil.
    def fin_event_id_of(path)
      link = PdfResults::SourceLink.call(pdf_path: path.to_s, data_root: @data_dir)
      FINEventId.parse_any(link['meetingURL'], link['manifestURL'])
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PdfExtractPlanner] link of #{path.basename} unreadable: #{e.class}: #{e.message}")
      nil
    end

    def row_verdict(path, row, outdated = nil)
      verdict = ->(reason, detail = {}) { Verdict.new(pdf_path: path.to_s, fin_event_id: row.fin_event_id, reason:, detail:) }
      reason = RowRules.reason(row, queued_now: @queued_fins.include?(row.fin_event_id), replacing: outdated&.lt4_path)
      return verdict.call(reason, { 'state' => row.state.to_s }) if reason
      return verdict.call(:profile_outdated_edited, outdated_detail(outdated)) if edited?(outdated)
      return verdict.call(:budget) unless @budget.positive?

      profile, reason = profile_for(path, outdated)
      return verdict.call(reason) if reason

      queue(path, row, profile, outdated) ? verdict.call(nil, { 'profile' => profile }) : verdict.call(:refused)
    end

    # [profile id, skip reason]: the known profile of an outdated extraction, else the detection's answer.
    def profile_for(path, outdated) = outdated ? [outdated.profile, nil] : @detection.call(path, memory_for(path))

    # True when a Data-Fix step of the outdated extraction's source holds edits (an unreadable one counts as edited);
    # false without an outdated extraction.
    def edited?(outdated)
      return false unless outdated

      DataFix::Pipeline.for(outdated.lt4_path, progress: Import::Progress::Null.new, actor: :auto).any_edited?
    rescue StandardError => e
      Rails.logger.warn("[SeasonBoard::PdfExtractPlanner] edit check of #{File.basename(outdated.lt4_path)} failed: #{e.class}: #{e.message}")
      true
    end

    def outdated_detail(outdated)
      { 'profile' => outdated.profile, 'from_version' => outdated.from_version, 'to_version' => outdated.to_version }
    end

    def queue(path, row, profile, outdated = nil)
      @queued_fins << row.fin_event_id
      queued = @dry_run || Scheduler.pdf_extract!(season_id: @season.id, fin_event_id: row.fin_event_id, pdf_path: path.to_s,
                                                  **(outdated ? { force: true, rebuild: true } : {}))
      return false unless queued

      @budget -= 1
      unless @dry_run
        data = { 'fin_event_id' => row.fin_event_id, 'profile' => profile }.merge(outdated ? outdated_detail(outdated) : {})
        record_event(QUEUED_EVENT, 'info', path, data)
      end
      true
    rescue StandardError => e
      # (the Scheduler closed the activity entry as failed; the state is refused: no outcome, a next pass may retry)
      Rails.logger.error("[SeasonBoard::PdfExtractPlanner] enqueue failed for #{path.basename}: #{e.class}: #{e.message}")
      PdfResults::ScanState.refuse!(path, 'enqueue_failed', "enqueue failed: #{e.message}")
      false
    end

    def memory_for(path) = @memories[path.to_s] ||= Memory.new(path)

    # A FOR_GOOD skip is written once per PDF content to the event log (never in a dry run).
    def note_for_good(verdict)
      return if @dry_run || !verdict.for_good?

      memory = memory_for(verdict.pdf_path)
      return if memory.noted?(verdict.reason)

      memory.note!(verdict.reason)
      record_event(SKIP_EVENT, %i[duplicate settled].include?(verdict.reason) ? 'info' : 'warning', verdict.pdf_path,
                   { 'reason' => verdict.reason.to_s, 'message' => I18n.t("pipeline_automation.pdf_extract.reasons.#{verdict.reason}"),
                     'fin_event_id' => verdict.fin_event_id }.merge(verdict.detail))
    end

    # (never raises: Ops.record_event!)
    def record_event(kind, level, pdf_path, data)
      Ops.record_event!(kind:, level:, actor: 'job', season_id: @season.id, subject_type: 'pdf', subject_key: File.basename(pdf_path.to_s),
                        link_path: pdf_link(pdf_path), data: data.merge('origin' => 'auto').compact)
    end

    def pdf_link(pdf_path)
      Rails.application.routes.url_helpers.sources_pdf_path(path: folder.relative(pdf_path))
    rescue StandardError
      nil
    end

    def log_pass(verdicts)
      queued, skipped = verdicts.partition(&:queued?)
      return if verdicts.empty?

      Rails.logger.info("[SeasonBoard::PdfExtractPlanner] season #{@season.id}: queued #{queued.map(&:name).join(', ').presence || '-'}; " \
                        "skipped #{skipped.map(&:reason).tally.map { |reason, count| "#{reason} #{count}" }.join(', ')}")
    end
  end
end
