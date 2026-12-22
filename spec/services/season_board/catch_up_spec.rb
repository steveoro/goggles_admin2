# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

# (0.20.53) The catch-up of a year pair: what one press of the board button plans and queues on the seasons of the
# pair other than the board's FIN season (temporary data dir; the pipeline facts, the DB index and the board snapshot
# stubbed; the Scheduler stubbed: what matters is what gets queued, and what never does).
RSpec.describe SeasonBoard::CatchUp do
  include SeasonBoardDiskFixtures

  let(:data_dir) { Dir.mktmpdir('catch-up') }
  let(:season) { FactoryBot.build_stubbed(:season, id: 232, begin_date: Date.new(2023, 10, 1), end_date: Date.new(2024, 9, 30)) }
  let(:board_season) { FactoryBot.build_stubbed(:season, id: 262, begin_date: Date.new(2026, 10, 1), end_date: Date.new(2027, 9, 30)) }
  let(:facts_by_base) { {} }
  let(:calendars) { [] }
  let(:board_counts) { {} }
  let(:pipeline_index) { instance_double(SeasonBoard::PipelineIndex) }
  let(:db_index) { instance_double(SeasonBoard::DbIndex, calendars:, meetings_without_calendar: []) }
  let(:run) { instance_double(Ops::PipelineRun, present?: true) }
  let(:lombardia) { '2024-02-10-Regionali_Lombardia' }
  let(:veneto) { '2024-03-02-Regionali_Veneto' }

  def path_for(folder, name) = File.join(data_dir, folder, '232', name)

  def catch_up(seasons: [season])
    indexes = { 232 => { disk: SeasonBoard::DiskIndex.new(season_id: 232, data_dir:), db: db_index, pipeline: pipeline_index } }
    described_class.new(seasons:, board_season:, data_dir:, indexes:)
  end

  def crawl!(base, fin_id:, results: true) = write_json('results.new', "#{base}.json", lt2_hash(fin_id:, results:))
  def pdf!(base) = write_file('pdfs', "#{base}-res.pdf", '%PDF-1.4')

  # Phase files of the source +base+, stamped as built by the pipeline (unstamped ones read as adopted, i.e. edited).
  def phase_files!(base, phases)
    pipe = DataFix::Pipeline.for(path_for('results.new', "#{base}.json"), progress: Import::Progress::Null.new, actor: :auto)
    phases.each do |phase|
      PhaseFileManager.new(pipe.phase_path(phase)).write!(data: { 'teams' => [], 'swimmers' => [] }, meta: {})
      pipe.send(:stamp_built!, phase)
    end
  end

  def calendar(name, date, fin_event_id:, meeting: nil, cancelled: false)
    SeasonBoard::DbIndex::CalendarInfo.new(id: fin_event_id.to_i, fin_event_id:, meeting_id: meeting&.id, meeting_code: nil, meeting_name: name,
                                           meeting_place: nil, scheduled_date: date.iso8601, year: date.year.to_s, month: date.month.to_s, cancelled:,
                                           results_link: nil, meeting:)
  end

  def meeting_with_results(id)
    SeasonBoard::DbIndex::MeetingInfo.new(id:, description: 'x', code: 'x', header_date: nil, cancelled: false, results_acquired: true, manifest: false,
                                          mir_count: 10, mrr_count: 0)
  end

  # Pipeline facts of the source +base+: needs review at step 2 (5 clean verdicts) unless overridden.
  def facts!(base, **overrides)
    facts_by_base[base] = SeasonBoard::PipelineIndex::Facts.new(
      source_id: nil, base:, source_path: path_for('results.new', "#{base}.json"), stage: 'needs_review', stage_reason: nil, review_phase: 2,
      review_count: 1, new_teams: 0, new_swimmers: 0, held: false, preparing: false, verdict_count: 5, fresh: true, edited_recorded: false,
      stale_phases: [], db_behind: false, collision_bases: [], last_run: nil, failed: false, source_changed: false, failed_phase: nil,
      failed_message: nil, highest_phase: nil, **overrides
    )
  end

  # A source prepared up to step 4, waiting for its Phase 5.
  def ready_up_to_four!(base, fin_id:)
    crawl!(base, fin_id:)
    phase_files!(base, 1..4)
    facts!(base, review_phase: 5, highest_phase: 4)
  end

  # A source holding Phase 5 (its staging rows), ready to commit unless overridden.
  def holder!(base, fin_id:, **overrides)
    crawl!(base, fin_id:)
    phase_files!(base, 1..5)
    facts!(base, stage: 'ready_to_commit', review_phase: nil, highest_phase: 5, **overrides)
  end

  def prepare_calls
    calls = []
    allow(SeasonBoard::Scheduler).to receive(:prepare!) { |**args| (calls << args) && run }
    calls
  end

  before(:each) do
    allow(pipeline_index).to receive(:for_entry) { |entry| facts_by_base[SeasonBoard::PipelineIndex.active_source(entry)&.base] }
    allow(SeasonBoard::Snapshot).to receive(:fetch).with(board_season).and_return(instance_double(SeasonBoard::Snapshot::Summary, state_counts: board_counts))
    allow(SeasonBoard::Scheduler).to receive(:prepare!).and_return(run)
  end

  after(:each) { FileUtils.rm_rf(data_dir) }

  it 'plans a prepare up to step 4 for each waiting source holding results, oldest first' do
    crawl!(veneto, fin_id: '150002')
    crawl!('Regionali_Sardegna', fin_id: nil)
    crawl!(lombardia, fin_id: '150001')
    plan = catch_up.plan
    expect(plan.prepares.map(&:base)).to eq([lombardia, veneto, 'Regionali_Sardegna'])
    expect(plan.prepares.first).to eq(described_class::Item.new(season_id: 232, path: path_for('results.new', "#{lombardia}.json"), base: lombardia,
                                                                date: Date.new(2024, 2, 10), name: 'Regionali Lombardia'))
    expect(plan.counts).to include(to_prepare: 3, pdfs: 0)
    expect(plan).to be_queued
  end

  it 'never plans a waiting file without results' do
    crawl!(lombardia, fin_id: '150001', results: false)
    expect(catch_up.plan).to have_attributes(prepares: [], queued?: false)
  end

  it 'leaves the board season out of the pair' do
    crawl!(lombardia, fin_id: '150001')
    expect(described_class.new(seasons: [board_season], board_season:, data_dir:).plan).to have_attributes(prepares: [], queued?: false)
  end

  describe 'result PDFs' do
    it 'plans the PDF of a meeting without results whose crawl holds none' do
      crawl!(lombardia, fin_id: '150001', results: false)
      pdf!(lombardia)
      calendars << calendar('Campionato Regionale Lombardia', Date.new(2024, 2, 10), fin_event_id: '150001')
      plan = catch_up.plan
      expect(plan.pdfs.map(&:path)).to eq([path_for('pdfs', "#{lombardia}-res.pdf")])
      expect(plan.pdfs.first).to have_attributes(base: "#{lombardia}-res", name: 'Regionali Lombardia', date: Date.new(2024, 2, 10))
      expect(plan.counts).to include(pdfs: 1, to_prepare: 0)
    end

    it 'leaves a PDF whose crawl holds results' do
      crawl!(lombardia, fin_id: '150001')
      pdf!(lombardia)
      calendars << calendar('Campionato Regionale Lombardia', Date.new(2024, 2, 10), fin_event_id: '150001')
      plan = catch_up.plan
      expect(plan).to have_attributes(pdfs: [], skipped: { "#{lombardia}-res" => :crawl_results })
      expect(plan.prepares.map(&:base)).to eq([lombardia])
    end

    it 'leaves a PDF of a meeting with results or cancelled, and one it cannot place' do
      pdf!(lombardia)
      pdf!(veneto)
      pdf!('2024-04-13-Trofeo_Nessuno')
      calendars << calendar('Regionali Lombardia', Date.new(2024, 2, 10), fin_event_id: '150001', meeting: meeting_with_results(19_001))
      calendars << calendar('Regionali Veneto', Date.new(2024, 3, 2), fin_event_id: '150002', cancelled: true)
      expect(catch_up.plan).to have_attributes(pdfs: [], skipped: { "#{lombardia}-res" => :results_in_db, "#{veneto}-res" => :cancelled,
                                                                    '2024-04-13-Trofeo_Nessuno-res' => :unplaced })
    end
  end

  describe 'staging (one source of the pair at a time)' do
    it 'stages only the oldest source ready up to step 4' do
      ready_up_to_four!(veneto, fin_id: '150002')
      ready_up_to_four!(lombardia, fin_id: '150001')
      plan = catch_up.plan
      expect(plan.next_up).to eq(described_class::Next.new(item: plan.next_up.item, request: SeasonBoard::PrepareRules::Request.new(mode: 'prepare', up_to: 5,
                                                                                                                                    phases: nil)))
      expect(plan.next_up.item.base).to eq(lombardia)
      expect(plan).to have_attributes(holder: plan.next_up.item, holder_staged: false, staging_wait: 0, prepares: [])
      expect(plan.counts).to include(awaiting_turn: 2, needs_review: 0)
    end

    it 'stages nothing while another source of the pair holds Phase 5, and names it as the holder' do
      ready_up_to_four!(lombardia, fin_id: '150001')
      holder!(veneto, fin_id: '150002')
      plan = catch_up.plan
      expect(plan).to have_attributes(next_up: nil)
      expect(plan.holder.base).to eq(veneto)
      expect(plan.counts).to include(awaiting_turn: 1, ready_to_commit: 1)
    end

    it 'stages nothing while the board season has a row in progress, and counts them (the prepares still go)' do
      board_counts.merge!(needs_review: 2, ready_to_commit: 1, results_ready: 1, in_review: 1, prepare_failed: 3, committed_with_results: 40)
      ready_up_to_four!(lombardia, fin_id: '150001')
      crawl!(veneto, fin_id: '150002')
      plan = catch_up.plan
      expect(plan).to have_attributes(next_up: nil, staging_wait: 5)
      expect(plan.prepares.map(&:base)).to eq([veneto])
    end

    it 'asks the holder for refresh_new_entities when the DB moved since its build' do
      holder!(veneto, fin_id: '150002', db_behind: true, fresh: false)
      ready_up_to_four!(lombardia, fin_id: '150001')
      plan = catch_up.plan
      expect(plan.next_up.item.base).to eq(veneto)
      expect(plan.next_up.request).to have_attributes(mode: 'refresh_new_entities', phases: nil)
    end

    # (0.20.53 final review C1) a second press while the staging of the oldest is queued or running
    it 'stages nothing while the oldest source of its turn is busy, and names it as the holder', :aggregate_failures do
      ready_up_to_four!(lombardia, fin_id: '150001')
      ready_up_to_four!(veneto, fin_id: '150002')
      [{ prepare_queued: true }, { preparing: true }, { leased: true }].each do |busy|
        facts!(lombardia, review_phase: 5, highest_phase: 4, **busy)
        plan = catch_up.plan
        expect(plan.next_up).to be_nil
        expect(plan).to have_attributes(holder: have_attributes(base: lombardia), holder_staged: false)
      end
    end

    # (0.20.53 final review I1) after a commit the oldest needs its matches refreshed or its phases rebuilt: it keeps its turn
    it 'keeps the turn of the oldest source needing a refresh or a rebuild, never staging the next one', :aggregate_failures do
      ready_up_to_four!(lombardia, fin_id: '150001')
      ready_up_to_four!(veneto, fin_id: '150002')
      facts!(lombardia, review_phase: 3, highest_phase: 4, stale_phases: [3], fresh: false)
      expect(catch_up.plan.next_up).to have_attributes(item: have_attributes(base: lombardia), request: have_attributes(mode: 'rebuild_stale', up_to: 5))

      facts!(lombardia, review_phase: 2, highest_phase: 4, db_behind: true, fresh: false,
                        last_run: Ops::PipelineRun.new(status: 'done', finished_at: 2.minutes.ago))
      plan = catch_up.plan
      expect(plan.next_up).to be_nil
      expect(plan.holder.base).to eq(lombardia)
    end

    it 'stages the oldest source ready up to step 4 right after its step-4 run (no 10-minute wait)' do
      ready_up_to_four!(lombardia, fin_id: '150001')
      ready_up_to_four!(veneto, fin_id: '150002')
      facts!(lombardia, review_phase: 5, highest_phase: 4, last_run: Ops::PipelineRun.new(status: 'done', finished_at: 2.minutes.ago))
      expect(catch_up.plan.next_up).to have_attributes(item: have_attributes(base: lombardia), request: have_attributes(mode: 'prepare', up_to: 5))
    end

    it 'leaves the turn to the next source when the oldest needs a decision of the operator' do
      ready_up_to_four!(lombardia, fin_id: '150001')
      ready_up_to_four!(veneto, fin_id: '150002')
      facts!(lombardia, review_phase: 2, highest_phase: 4)
      expect(catch_up.plan.next_up.item.base).to eq(veneto)
    end

    # (0.20.53 final review M1) while the board season has rows in progress, only a refresh (phases 2-3, no staging rows)
    it 'lets the holder only refresh its matches while the board season has rows in progress', :aggregate_failures do
      board_counts[:needs_review] = 1
      holder!(veneto, fin_id: '150002', stale_phases: [5], fresh: false)
      expect(catch_up.plan).to have_attributes(next_up: nil, holder: have_attributes(base: veneto), holder_staged: true)

      facts!(veneto, stage: 'ready_to_commit', review_phase: nil, highest_phase: 5, db_behind: true, fresh: false)
      expect(catch_up.plan.next_up.request).to have_attributes(mode: 'refresh_new_entities')
    end

    it 'counts a Phase 5 blocked by collisions apart from the reviews' do
      holder!(veneto, fin_id: '150002', stage: 'blocked', review_phase: 5, collision_bases: ['other'])
      expect(catch_up.plan.counts).to include(collisions: 1, needs_review: 0, ready_to_commit: 0)
    end
  end

  it 'skips held, busy, edited and already-imported sources' do
    crawl!(lombardia, fin_id: '150001')
    facts!(lombardia, stage: 'new', verdict_count: 0, held: true)
    crawl!(veneto, fin_id: '150002')
    facts!(veneto, stage: 'new', verdict_count: 0, prepare_queued: true)
    edited = '2024-04-13-Regionali_Emilia'
    crawl!(edited, fin_id: '150003')
    phase_files!(edited, [1])
    facts!(edited, stage: 'failed', verdict_count: 1, failed: true, source_changed: true, highest_phase: 1, edited_recorded: true)
    imported = '2024-05-04-Regionali_Puglia'
    crawl!(imported, fin_id: '150004')
    phase_files!(imported, [1])
    stop = Ops::PipelineRun.new(status: 'refused', error: 'already_imported', finished_at: 2.hours.ago)
    facts!(imported, verdict_count: 1, highest_phase: 1, last_run: stop)

    plan = catch_up.plan
    expect(plan.prepares).to be_empty
    expect(plan.skipped).to eq(lombardia => :held, veneto => :busy, edited => :edited, imported => :already_imported)
    expect(plan.counts).to include(already_imported: 1, needs_review: 0, to_prepare: 0)
    expect(plan.next_up).to be_nil
  end

  # (0.20.53 final review M5) a structure-only review whose results arrived as another file: switched by hand
  it 'counts a structure-only review whose results wait on disk as a review to switch, never a candidate', :aggregate_failures do
    crawl!(lombardia, fin_id: '150001', results: false)
    phase_files!(lombardia, 1..2)
    crawl!("#{lombardia}-bis", fin_id: '150001')
    plan = catch_up.plan
    expect(plan.counts).to include(needs_switch: 1, to_prepare: 0)
    expect(plan.prepares).to be_empty
  end

  it 'prepares a source stopped as already imported again once its file changed' do
    crawl!(lombardia, fin_id: '150001')
    phase_files!(lombardia, [1])
    stop = Ops::PipelineRun.new(status: 'refused', error: 'already_imported', finished_at: 2.hours.ago)
    facts!(lombardia, verdict_count: 1, highest_phase: 1, last_run: stop, changed_since_run: true)
    expect(catch_up.plan.prepares.map(&:base)).to eq([lombardia])
  end

  describe '#call' do
    it 'queues the reads and the prepares at the catch-up priority, and nothing twice on a second press' do
      crawl!(lombardia, fin_id: '150001')
      pdf!(veneto)
      calendars << calendar('Regionali Veneto', Date.new(2024, 3, 2), fin_event_id: '150002')
      calls = prepare_calls
      pdf_path = path_for('pdfs', "#{veneto}-res.pdf")

      result = nil
      expect { result = catch_up.call }.to have_enqueued_job(PdfExtractJob)
        .with(pdf_path:, origin: 'operator', season_id: 232, prepare_up_to: 4).at_priority(30)
      expect(calls).to eq([{ season_id: 232, source_path: path_for('results.new', "#{lombardia}.json"), origin: :operator, up_to: 4,
                             stop_if_imported: true, priority: 30 }])
      expect(result).to have_attributes(prepares: [have_attributes(base: lombardia)], pdfs: [have_attributes(path: pdf_path)])
      expect(PdfResults::ScanState.read(pdf_path)).to be_pending

      facts!(lombardia, stage: 'new', verdict_count: 0, prepare_queued: true)
      expect { result = catch_up.call }.not_to have_enqueued_job(PdfExtractJob)
      expect(calls.size).to eq(1)
      expect(result).to have_attributes(queued?: false, skipped: { lombardia => :busy, "#{veneto}-res" => :pending })
    end

    it 'queues the staging of the next source first, with its request' do
      ready_up_to_four!(lombardia, fin_id: '150001')
      crawl!(veneto, fin_id: '150002')
      calls = prepare_calls
      catch_up.call
      expect(calls.first).to eq(season_id: 232, source_path: path_for('results.new', "#{lombardia}.json"), origin: :operator, up_to: 5, mode: 'prepare',
                                phases: nil, stop_if_imported: true, priority: 30)
      expect(calls.second).to include(source_path: path_for('results.new', "#{veneto}.json"), up_to: 4, stop_if_imported: true)
    end

    it 'leaves a refused prepare out of what it queued' do
      crawl!(lombardia, fin_id: '150001')
      allow(SeasonBoard::Scheduler).to receive(:prepare!).and_return(false)
      expect(catch_up.call).to have_attributes(prepares: [], skipped: { lombardia => :refused })
    end
  end
end
