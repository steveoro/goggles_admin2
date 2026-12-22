# frozen_string_literal: true

require 'rails_helper'

# Phase 10 automation boundary (static): jobs, planners, the Season board services, the Data-Fix pipeline and the
# inbox may crawl, extract, build phases 1-5 and flag issues, but no code path from them leads to a commit or a push.
# The commit and push entry points are named only where an operator click starts them.
RSpec.describe 'Automation boundary' do # rubocop:disable RSpec/DescribeClass
  # Names that commit or push.
  FORBIDDEN = /\b(?:DataFixCommitJob|DataFix::CommitRunner|CommitRunner|Committers::Main|Outbox::PushJob|PushJob|commit_all)\b/ # rubocop:disable Lint/ConstantDefinitionInBlock,RSpec/LeakyConstantDeclaration

  # The automation side (scanned).
  let(:scanned_globs) do
    %w[app/jobs/**/*.rb app/services/season_board/**/*.rb app/services/data_fix/pipeline.rb app/services/data_fix/pipeline/**/*.rb
       app/services/data_fix/automation.rb app/services/inbox/**/*.rb app/controllers/season_board_controller.rb app/controllers/season_board/**/*.rb
       app/controllers/automation_controller.rb app/services/sources.rb app/services/sources/**/*.rb app/controllers/sources/**/*.rb
       app/services/crawler/**/*.rb app/strategies/pdf_manifests/**/*.rb app/strategies/pdf_results/scan_*.rb
       app/services/federnuoto_watch.rb app/services/federnuoto_watch/**/*.rb app/controllers/federnuoto_watch_controller.rb
       app/strategies/pdf_results/profile_{draft,assist,store}*.rb app/strategies/pdf_results/profile_{draft,assist,store}/**/*.rb
       app/strategies/pdf_results/profile_trial.rb app/strategies/pdf_results/extraction.rb app/strategies/pdf_results/lt4_writer.rb
       app/strategies/pdf_results/source_link.rb]
  end

  # Files allowed to name them: the two jobs themselves, and the failed-job list that refuses to retry them.
  let(:allowed) do
    {
      'app/jobs/data_fix_commit_job.rb' => nil, 'app/jobs/outbox/push_job.rb' => nil,
      'app/services/inbox/sources/failed_jobs.rb' => /PROTECTED_JOBS = /
    }
  end
  # The prepare path: the jobs, the pipeline and its solvers / populator / verifier / verdicts, the guards and the DB
  # sync gate they call, the board services, the PDF and category helpers.
  let(:prepare_path_globs) do
    %w[app/jobs/data_fix_prepare_job.rb app/jobs/pipeline_planner_job.rb app/jobs/manifest_extract_job.rb app/jobs/meeting_crawl_job.rb
       app/services/data_fix/**/*.rb app/strategies/import/**/*.rb app/services/drift/**/*.rb app/services/season_board/**/*.rb
       app/services/phase3/**/*.rb app/strategies/pdf_results/**/*.rb app/strategies/pdf_manifests/**/*.rb app/services/inbox/**/*.rb
       app/services/federnuoto_watch/**/*.rb app/jobs/federnuoto_watch_job.rb app/jobs/season_recheck_job.rb app/jobs/source_crawl_job.rb]
  end

  # [path, line number, line] of every non-comment line naming a forbidden constant.
  def offenses(globs)
    globs.flat_map { |glob| Rails.root.glob(glob) }.uniq.flat_map do |file|
      path = file.relative_path_from(Rails.root).to_s
      file.readlines.each_with_index.filter_map do |line, index|
        code = line.chomp.sub(/#(?!\{).*\z/, '') # (comments may explain the boundary; '#{' is an interpolation)
        [path, index + 1, line.strip] if FORBIDDEN.match?(code)
      end
    end
  end

  it 'finds no commit or push entry point in the jobs, planners, board services, pipeline and inbox' do
    unexpected = offenses(scanned_globs).reject do |path, _number, line|
      allowed.key?(path) && (allowed[path].nil? || allowed[path].match?(line))
    end
    expect(unexpected).to eq([])
  end

  it 'enqueues DataFixCommitJob only from the commit controller and Outbox::PushJob only from the Outbox controller' do
    enqueues = offenses(%w[app/**/*.rb lib/**/*.rb]).select { |_path, _number, line| line.match?(/(?:DataFixCommitJob|PushJob)\.(?:perform|set)/) }
    expect(enqueues.map(&:first).uniq.sort).to eq(%w[app/controllers/data_fix/commits_controller.rb app/controllers/outbox_controller.rb])
  end

  it 'runs the commit (CommitRunner, Committers::Main, commit_all) only from the commit controller, the runner and the commit job' do
    runs = offenses(%w[app/**/*.rb lib/**/*.rb]).select { |_path, _number, line| line.match?(/CommitRunner\.new|Committers::Main\.new|\.commit_all/) }
    # (app/strategies/import/committers/main.rb defines commit_all itself)
    expect(runs.map(&:first).uniq.sort - ['app/strategies/import/committers/main.rb'])
      .to eq(%w[app/controllers/data_fix/commits_controller.rb app/jobs/data_fix_commit_job.rb app/services/data_fix/commit_runner.rb])
  end

  it 'makes no remote write from the prepare path: its only API call is the read-only DB sync GET of the drift gate' do
    lines = prepare_path_globs.flat_map { |glob| Rails.root.glob(glob) }.uniq.flat_map do |file|
      path = file.relative_path_from(Rails.root).to_s
      file.readlines.each_with_index.filter_map do |line, index|
        code = line.chomp.sub(/#(?!\{).*\z/, '')
        [path, index + 1, code.strip] if code.match?(/APIProxy\.(?:call|post|put|patch|delete|execute)\b|Outbox::(?:Pusher|RemoteActions)/)
      end
    end
    # (documented exception: Drift::Fingerprint.remote, the light 'tools/db_fingerprint' GET of DataFix::Guards / Drift::Gate)
    expect(lines.map(&:first)).to eq(['app/services/drift/fingerprint.rb'])
    expect(lines.map(&:last)).to all(include('method: :get'))
  end

  it 'gives the prepare and planner jobs no retry handler' do
    expect(DataFixPrepareJob.rescue_handlers).to be_empty
    expect(PipelinePlannerJob.rescue_handlers).to be_empty
  end

  # Phase 15: the manual crawls, PDF scans and manifest extractions are queued only by an operator click (the Sources
  # controllers), the Season board scheduler and the Sources manifest queue: never by a commit or push path.
  it 'enqueues SourceCrawlJob, PdfScanJob, PdfExtractJob and ManifestExtractJob only from the Sources pages and the board scheduler' do
    enqueues = Rails.root.glob('{app,lib}/**/*.rb').flat_map do |file|
      path = file.relative_path_from(Rails.root).to_s
      file.readlines.filter_map do |line|
        code = line.chomp.sub(/#(?!\{).*\z/, '')
        path if code.match?(/\b(?:SourceCrawlJob|PdfScanJob|PdfExtractJob|ManifestExtractJob)\b.*\.perform_(?:later|now)\b/)
      end
    end
    expect(enqueues.uniq.sort).to eq(%w[app/controllers/sources/crawls_controller.rb app/controllers/sources/pdfs_controller.rb
                                        app/services/season_board/scheduler.rb app/services/sources/manifest_queue.rb])
    expect([SourceCrawlJob, PdfScanJob, PdfExtractJob, ManifestExtractJob].map(&:rescue_handlers)).to all(be_empty)
  end

  # P11b: the automatic result-PDF extraction (switch 'auto_pdf_extract', off by default) has one way in: the planner
  # step, behind its switch, calling the one Scheduler entry; every other PdfExtractJob is an operator click.
  describe 'the automatic result-PDF extraction (P11b)' do
    # [path, code] of the non-comment lines of app/ and lib/ matching the regexp.
    def code_lines(regexp)
      Rails.root.glob('{app,lib}/**/*.rb').flat_map do |file|
        path = file.relative_path_from(Rails.root).to_s
        file.readlines.map { |line| line.chomp.sub(/#(?!\{).*\z/, '') }.grep(regexp).map { |code| [path, code.strip] }
      end
    end

    # (0.20.53) plus the catch-up of a year pair (SeasonBoard::CatchUp::Queue), an operator press: origin 'operator'.
    it 'enqueues PdfExtractJob only from the Sources PDF controller and the catch-up (operator), and SeasonBoard::Scheduler.pdf_extract! (automatic)' do
      enqueues = code_lines(/\bPdfExtractJob\b.*\.(?:perform_(?:later|now)|set)\b/)
      expect(enqueues.map(&:first).uniq.sort)
        .to eq(%w[app/controllers/sources/pdfs_controller.rb app/services/season_board/catch_up/queue.rb app/services/season_board/scheduler.rb])
      catch_up = Rails.root.join('app/services/season_board/catch_up/queue.rb').read[/      def read\(item\).*?\n      end\n/m]
      expect(catch_up).to include("origin: 'operator'")
      expect(catch_up).not_to include("'auto'")
      expect(enqueues.select { |path, _code| path.end_with?('scheduler.rb') }.map(&:last))
        .to eq(["PdfExtractJob.set(priority: AUTO_PRIORITY).perform_later(pdf_path: pdf_path.to_s, origin: 'auto', fin_event_id: fin_event_id.to_s, " \
                'season_id:, **again)'])
      scheduler = Rails.root.join('app/services/season_board/scheduler.rb').read
      expect(scheduler[/def self\.pdf_extract!.*?\n    end\n/m]).to include('PdfExtractJob')
      expect(scheduler.scan('PdfExtractJob.set').size).to eq(1)
    end

    it 'calls Scheduler.pdf_extract! only from the planner step, which checks its switch first' do
      callers = code_lines(/\bpdf_extract!\(/).reject { |_path, code| code.start_with?('def self.pdf_extract!') }
      expect(callers.map(&:first).uniq).to eq(%w[app/services/season_board/pdf_extract_planner.rb])
      planner = Rails.root.join('app/services/season_board/pdf_extract_planner.rb').read
      expect(planner[/    def call\(rows\)\n.*?\n    end\n/m]).to include('return [] unless @season && DataFix::Automation.enabled?(:auto_pdf_extract)')
      pipeline = Rails.root.join('app/services/season_board/pipeline_planner.rb').read
      expect(pipeline[/def plan_pdf_extractions.*?\n    end\n/m]).to include('return [] unless DataFix::Automation.enabled?(:auto_pdf_extract)')
      expect(code_lines(/PdfExtractPlanner\.new/).map(&:first).uniq).to eq(%w[app/services/season_board/pipeline_planner.rb])
    end

    it 'keeps the switch opt-in (off unless stored true), and an automatic run refuses to start with it off' do
      expect(DataFix::Automation::OPT_IN).to include(:auto_pdf_extract)
      expect(DataFix::Automation.enabled?(:auto_pdf_extract)).to be false
      expect(Rails.root.join('app/jobs/pdf_extract_job.rb').read)
        .to include("return refuse(pdf_path, 'automation_paused') if auto? && !DataFix::Automation.enabled?(:auto_pdf_extract)")
    end
  end

  # 0.20.30: a provider crawl (FICR, Go&Swim) linked to a board row is prepared by itself only with the opt-in switch
  # 'auto_crawl_fallback' on: the planner's two automatic paths (prepare, results handover) and the job check it.
  it 'gates the automatic prepare of a provider crawl behind the opt-in auto_crawl_fallback switch' do
    expect(DataFix::Automation::OPT_IN).to include(:auto_crawl_fallback)
    expect(DataFix::Automation.enabled?(:auto_crawl_fallback)).to be false
    planner = Rails.root.join('app/services/season_board/pipeline_planner.rb').read
    expect(planner[/    def prepare_request\(row\).*?\n    end\n/m]).to include('return skip(row, crawl_refusal(row)) if crawl_refusal(row)')
    expect(planner[/    def hand_over_results\(rows\).*?\n    end\n/m]).to include('next skip(row, crawl_refusal(row)) if crawl_refusal(row)')
    expect(planner[/    def crawl_refusal\(row\).*?\n    end\n/m]).to include('return :crawl_fallback_off if crawl_fallback_off?(row)')
    expect(Rails.root.join('app/jobs/data_fix_prepare_job.rb').read)
      .to include("raise Stop.new('refused', 'crawl_fallback_off') if @origin == 'auto' && crawl_fallback_off?")
  end

  # 0.20.31: with the switch on, a provider crawl is prepared by itself only when the source rule chooses it
  # (DataFix::SourceChoice): the same two planner paths and the job check it.
  it 'prepares a provider crawl by itself only when the source rule chooses it' do
    planner = Rails.root.join('app/services/season_board/pipeline_planner.rb').read
    expect(planner[/    def crawl_refusal\(row\).*?\n    end\n/m]).to include('crawl_not_chosen(row)')
    expect(Rails.root.join('app/jobs/data_fix_prepare_job.rb').read)
      .to include("raise Stop.new('refused', crawl_not_chosen) if @origin == 'auto' && crawl_not_chosen")
  end

  # 0.20.32: the daily check of the FICR and Go&Swim lists sends a request only with the opt-in switch
  # 'auto_external_watch' on; the operator's Check now is the only other caller.
  it 'gates the automatic check of the external sites behind the opt-in auto_external_watch switch' do
    expect(DataFix::Automation::OPT_IN).to include(:auto_external_watch)
    expect(DataFix::Automation.enabled?(:auto_external_watch)).to be false
    expect(Rails.root.join('app/jobs/external_watch_job.rb').read)
      .to include("return :refused if @origin == 'auto' && !DataFix::Automation.enabled?(:auto_external_watch)")
    callers = Rails.root.glob('app/**/*.rb').flat_map do |file|
      path = file.relative_path_from(Rails.root).to_s
      file.readlines.filter_map { |line| path if line.chomp.sub(/#(?!\{).*\z/, '').match?(/\bExternalWatch::Run\.call\b/) }
    end
    expect(callers.uniq).to eq(%w[app/jobs/external_watch_job.rb])
  end

  # 0.20.34 (E3): the automatic crawl of the sure matches runs only with the opt-in switch 'auto_external_crawl' on,
  # queued only by ExternalWatch::CrawlPlanner (itself called only by ExternalWatchJob); the operator's crawl and
  # check are enqueued only by their controller actions and the rake task.
  it 'gates the automatic crawl of the external matches behind the opt-in auto_external_crawl switch' do
    expect(DataFix::Automation::OPT_IN).to include(:auto_external_crawl)
    expect(DataFix::Automation.enabled?(:auto_external_crawl)).to be false
    expect(SourceCrawlJob::AUTO_SWITCHES).to eq('calendar' => :auto_calendar, 'ficr' => :auto_external_crawl, 'goandswim' => :auto_external_crawl)
    expect(Rails.root.join('app/services/external_watch/crawl_planner.rb').read)
      .to include('return [] unless DataFix::Automation.enabled?(:auto_external_crawl)')
    callers = lambda do |regexp|
      Rails.root.glob('{app,lib}/**/*.{rb,rake}').flat_map do |file|
        path = file.relative_path_from(Rails.root).to_s
        file.readlines.filter_map { |line| path if line.chomp.sub(/#(?!\{).*\z/, '').match?(regexp) }
      end.uniq.sort
    end
    expect(callers.call(/\bExternalWatch::CrawlPlanner\.call\b/)).to eq(%w[app/jobs/external_watch_job.rb])
    expect(callers.call(/Scheduler\.provider_crawl!\(.*origin: :auto/)).to eq(%w[app/services/external_watch/crawl_planner.rb])
    expect(callers.call(/Scheduler\.provider_crawl!\(/))
      .to eq(%w[app/controllers/external_listings_controller.rb app/services/external_watch/crawl_planner.rb])
    expect(callers.call(/ExternalWatchJob\.perform_(?:later|now)\(origin: 'operator'\)/))
      .to eq(%w[app/controllers/season_board_controller.rb lib/tasks/external_watch.rake])
  end

  # P10: the layout profile draft (deterministic draft, optional LLM proposal) is queued only by an operator click on
  # the profile review of a PDF; it saves nothing (the operator saves the reviewed profile).
  it 'enqueues PdfProfileDraftJob only from the Sources PDF profiles controller' do
    enqueues = Rails.root.glob('{app,lib}/**/*.rb').flat_map do |file|
      path = file.relative_path_from(Rails.root).to_s
      file.readlines.filter_map { |line| path if line.chomp.sub(/#(?!\{).*\z/, '').match?(/\bPdfProfileDraftJob\b.*\.perform_(?:later|now)\b/) }
    end
    expect(enqueues.uniq).to eq(%w[app/controllers/sources/pdf_profiles_controller.rb])
    expect(PdfProfileDraftJob.rescue_handlers).to be_empty
  end

  # 0.10.103: the calendar automation chain (FIN change -> 'Eventi' calendar crawl -> meeting crawls -> prepares ->
  # automatic dismissal of the alert) only crawls and acknowledges the watcher state.
  describe 'the calendar automation chain (0.10.103)' do
    let(:chain_files) do
      %w[app/services/season_board/calendar_planner.rb app/services/season_board/change_chain.rb app/services/season_board/crawl_planner.rb
         app/services/season_board/scheduler.rb app/services/federnuoto_watch/parity.rb app/services/federnuoto_watch/parity_check.rb
         app/services/federnuoto_watch/acknowledge.rb app/services/federnuoto_watch/progress.rb app/services/inbox/sources/fin_notice.rb
         app/jobs/pipeline_planner_job.rb app/jobs/federnuoto_watch_job.rb app/jobs/season_recheck_job.rb]
    end

    # Non-comment lines of the file matching the regexp.
    def code_lines(path, regexp)
      Rails.root.join(path).readlines.map { |line| line.chomp.sub(/#(?!\{).*\z/, '') }.grep(regexp)
    end

    it 'never names the calendar_results kind (processing a whole calendar stays an operator click)' do
      expect(chain_files.flat_map { |path| code_lines(path, /calendar_results/) }).to eq([])
      expect(SourceCrawlJob::AUTO_KINDS).to eq(%w[calendar ficr goandswim]) # (0.20.34: the sure FICR / Go&Swim matches)
    end

    it 'names no commit, push or maintenance apply entry point, and writes no local calendar or meeting' do
      apply = /\b(?:DataFixCommitJob|CommitRunner|Committers::Main|PushJob|commit_all|Maintenance::RunJob|RunJob|SqlRunner|CalendarLinker|Outbox::Writer)\b/
      expect(chain_files.flat_map { |path| code_lines(path, apply).map { |line| [path, line.strip] } }).to eq([])
      db_models = /GogglesDb::(?!Season\b)\w+/
      expect(chain_files.flat_map { |path| code_lines(path, db_models).map { |line| [path, line.strip] } }).to eq([])
    end

    it 'enqueues the calendar crawl only through the Scheduler, and the meeting crawls only through Scheduler.crawl!' do
      enqueues = chain_files.flat_map { |path| code_lines(path, /\b(?:SourceCrawlJob|MeetingCrawlJob)\b.*\.perform_(?:later|now)\b/).map { path } }
      expect(enqueues.uniq).to eq(%w[app/services/season_board/scheduler.rb])
    end

    it 'can never request the calendar_results kind: the default Eventi request, the Scheduler and an automatic SourceCrawlJob' do
      season = GogglesDb::Season.last
      expect(Sources::CrawlRequest.eventi_calendar(season).kind).to eq('calendar')
      FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
      allow(SeasonBoard::Notifier).to receive(:ping)
      expect { SeasonBoard::Scheduler.calendar_crawl!(season:, origin: :auto) }
        .to have_enqueued_job(SourceCrawlJob).with(hash_including(kind: 'calendar', origin: 'auto'))

      crawler = instance_double(CrawlerClient)
      SourceCrawlJob.crawler_client_factory = -> { crawler }
      key = SeasonBoard::ActivityLog.source_key('crawl:calendar_results', '/x.csv')
      SourceCrawlJob.perform_now(kind: 'calendar_results', season_id: season.id, file_path: '/x.csv', key:, origin: 'auto')
      expect(SeasonBoard::ActivityLog.new.entry(key, :crawl))
        .to have_attributes(status: :failed, message: I18n.t('sources.crawl.auto_kind_refused', kind: 'calendar_results'))
    ensure
      SourceCrawlJob.crawler_client_factory = -> { CrawlerClient.new }
      FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    end

    it 'gives the watcher and the results re-check jobs no retry handler' do
      expect([FedernuotoWatchJob, SeasonRecheckJob].map(&:rescue_handlers)).to all(be_empty)
    end
  end
end
