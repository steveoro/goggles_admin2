# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

# P11b: the automatic result-PDF extraction step, on a real board build (temporary data dir, ops test DB). The PDFs are
# empty files, the profile detection and the Scheduler are stubbed: what matters is what gets queued, and why the rest
# is skipped.
RSpec.describe SeasonBoard::PdfExtractPlanner do
  include SeasonBoardDiskFixtures
  include ActiveSupport::Testing::TimeHelpers

  let(:data_dir) { Dir.mktmpdir('pdf-extract-planner') }
  let(:season) { FactoryBot.build_stubbed(:season, id: 262, begin_date: Date.new(2026, 9, 1), end_date: Date.new(2027, 8, 31)) }
  let(:activity_log) { SeasonBoard::ActivityLog.new }
  let(:calendars) { {} }
  let(:db_index) do
    instance_double(SeasonBoard::DbIndex, duplicate_fin_event_ids: [], orphans: []).tap do |dbl|
      allow(dbl).to receive(:calendar_for) { |fin_id| calendars[fin_id.to_s] }
    end
  end
  let(:detections) { [] }
  let(:profile_for) { {} }
  let(:detector) do
    lambda do |path|
      detections << File.basename(path)
      answer = profile_for.fetch(File.basename(path), 'fin')
      raise answer if answer.is_a?(Exception)

      answer
    end
  end
  let(:scheduled) { [] }
  let(:scheduler_answer) { true }
  let(:ledger) { {} }

  def fin_row(fin)
    { 'year' => '2026', 'date' => '08/11', 'name' => "Meeting #{fin}", 'place' => 'Somewhere', 'url' => results_url(fin), 'info' => '',
      'key' => "2026 | 08/11 | Meeting #{fin}" }
  end

  def board_rows(fins)
    SeasonBoard::Builder.new(season:, rows: fins.map { |fin| fin_row(fin) }, disk_index: SeasonBoard::DiskIndex.new(season_id: 262, data_dir:),
                             db_index:, activity_log:, today: Date.new(2026, 11, 12)).call.rows
  end

  # A result PDF (an empty file) linked to +fin+ by the download ledger (nil: no link), with mtime +age+ ago.
  def pdf!(name, fin: nil, age: 1.day, aliases: [])
    path = write_file('pdfs', name)
    File.utime((Time.current - age).to_time, (Time.current - age).to_time, path)
    ledger[name] = { 'url' => "https://example.org/#{name}", 'meetingURL' => fin && results_url(fin), 'aliases' => aliases }.compact
    write_json('pdfs', 'downloads.json', { 'version' => 1, 'files' => ledger })
    File.realpath(path)
  end

  def planner(**options) = described_class.new(season:, data_dir:, detector:, **options)

  def verdicts(fins, **options) = planner(**options).evaluate(board_rows(fins))

  def reasons(fins, **options) = verdicts(fins, **options).to_h { |verdict| [verdict.name, verdict.reason] }

  # A meeting of +fin+ in the local DB (results_acquired / mir_count / mrr_count in +meeting_attrs+).
  def link!(fin, **meeting_attrs)
    meeting = SeasonBoard::DbIndex::MeetingInfo.new(
      id: 19_000 + (fin.to_i % 1000), description: 'Local meeting', code: "m#{fin}", header_date: Date.new(2026, 11, 8), cancelled: false,
      results_acquired: false, manifest: true, mir_count: 0, mrr_count: 0, **meeting_attrs
    )
    calendars[fin] = SeasonBoard::DbIndex::CalendarInfo.new(
      id: 1700 + (fin.to_i % 1000), fin_event_id: fin, meeting_id: meeting.id, meeting_code: meeting.code, meeting_name: 'Local meeting',
      meeting_place: 'Somewhere', scheduled_date: '8', year: '2026', month: 'Nov', cancelled: false, results_link: nil, meeting:
    )
  end

  # A finished extraction of +path+ (outcome +status+), as PdfExtractJob stores it.
  def extracted!(path, status: :no_profile)
    PdfResults::ScanState.start!(path, {}, engine: 'profile')
    PdfResults::ScanState.finish_extraction!(path, PdfResults::Extraction::Result.new(status:, message: 'm', lt4_path: nil, profile_id: nil, report: nil))
  end

  def skip_events = Ops::Event.where(kind: described_class::SKIP_EVENT).order(:id)

  before(:each) do
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    DataFix::Automation.store!(:auto_pdf_extract, true)
    allow(SeasonBoard::Scheduler).to receive(:pdf_extract!) { |**args| (scheduled << args) && scheduler_answer }
  end

  after(:each) do
    FileUtils.rm_rf(data_dir)
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
  end

  describe '#call' do
    it 'queues a result PDF of a row without results, through the Scheduler, and answers its FIN id' do
      path = pdf!('2026-11-08-meeting-res.pdf', fin: '150091')
      expect(planner.call(board_rows(%w[150091]))).to eq(%w[150091])
      expect(scheduled).to eq([{ season_id: 262, fin_event_id: '150091', pdf_path: path }])
      expect(Ops::Event.where(kind: described_class::QUEUED_EVENT).last)
        .to have_attributes(level: 'info', subject_type: 'pdf', subject_key: '2026-11-08-meeting-res.pdf', season_id: 262)
      expect(Ops::Event.where(kind: described_class::QUEUED_EVENT).last.data).to include('fin_event_id' => '150091', 'profile' => 'fin', 'origin' => 'auto')
    end

    it 'does nothing at all with the switch off (never stored, stored off, or the master switch off)' do
      pdf!('a-res.pdf', fin: '150091')
      [-> { Ops::Setting.where(key: 'automation.auto_pdf_extract').delete_all },
       -> { DataFix::Automation.store!(:auto_pdf_extract, false) },
       -> { DataFix::Automation.store!(:auto_pdf_extract, true) && DataFix::Automation.store!(:enabled, false) }].each do |switch_off|
        switch_off.call
        allow(SeasonBoard::PdfExtractPlanner::PdfFolder).to receive(:new).and_call_original
        expect(planner.call(board_rows(%w[150091]))).to eq([])
        expect(SeasonBoard::PdfExtractPlanner::PdfFolder).not_to have_received(:new)
      end
      expect(scheduled).to be_empty
      expect(detections).to be_empty
      expect(Ops::Event.where(kind: [described_class::QUEUED_EVENT, described_class::SKIP_EVENT])).to be_empty
    end

    it 'does nothing with ADMIN2_AUTOMATION=0 or without the ops DB' do
      pdf!('a-res.pdf', fin: '150091')
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('ADMIN2_AUTOMATION', '').and_return('0')
      expect(planner.call(board_rows(%w[150091]))).to eq([])
      allow(ENV).to receive(:fetch).with('ADMIN2_AUTOMATION', '').and_return('')
      allow(Ops).to receive(:available?).and_return(false)
      expect(planner.call(board_rows(%w[150091]))).to eq([])
      expect(scheduled).to be_empty
    end
  end

  describe 'the file rules' do
    it 'skips a PDF whose LT4 is in results.new or results.done, or whose legacy JSON exists' do
      pdf!('a-res.pdf', fin: '150091')
      pdf!('b-res.pdf', fin: '150092')
      pdf!('c-res.pdf', fin: '150093')
      write_json('results.new', 'a-res-lt4.json', lt4_hash(fin_id: '150091', results: true))
      write_json('results.done', 'b-res-lt4.json', lt4_hash(fin_id: '150092', results: true))
      write_json('results.new', 'c-res.json', lt2_hash(fin_id: '150093', results: true))
      expect(reasons(%w[150091 150092 150093])).to eq('a-res.pdf' => :lt4_exists, 'b-res.pdf' => :lt4_exists, 'c-res.pdf' => :legacy_output)
      expect(detections).to be_empty
    end

    it 'skips a ledger alias (a duplicate download), keeping its main file' do
      pdf!('main-res.pdf', fin: '150091', aliases: ['copy-res.pdf'], age: 2.days)
      pdf!('copy-res.pdf', fin: '150091')
      ledger.delete('copy-res.pdf')
      write_json('pdfs', 'downloads.json', { 'version' => 1, 'files' => ledger })
      expect(reasons(%w[150091])).to eq('main-res.pdf' => nil, 'copy-res.pdf' => :duplicate)
    end

    it 'skips a PDF with a scan or an extraction pending (any origin)' do
      legacy = pdf!('a-res.pdf', fin: '150091')
      profile = pdf!('b-res.pdf', fin: '150092')
      PdfResults::ScanState.queue!(legacy, {})
      PdfResults::ScanState.queue!(profile, {}, engine: 'profile')
      expect(reasons(%w[150091 150092])).to eq('a-res.pdf' => :pending, 'b-res.pdf' => :pending)
    end

    it 'never retries a settled extraction of the same file (no_profile, failed, exists, stale), unless the file changed' do
      names = %w[np-res.pdf failed-res.pdf exists-res.pdf stale-res.pdf newer-res.pdf]
      paths = names.each_with_index.map { |name, index| pdf!(name, fin: "15009#{index}") }
      extracted!(paths[0], status: :no_profile)
      extracted!(paths[1], status: :failed)
      extracted!(paths[2], status: :exists)
      travel_to(4.hours.ago) { PdfResults::ScanState.start!(paths[3], {}, engine: 'profile') }
      extracted!(paths[4], status: :failed)
      File.write(paths[4], 'a newer copy')
      expect(reasons(%w[150090 150091 150092 150093 150094]))
        .to eq('np-res.pdf' => :settled, 'failed-res.pdf' => :settled, 'exists-res.pdf' => :settled, 'stale-res.pdf' => :settled,
               'newer-res.pdf' => nil)
    end

    it 'does not take a refused automatic run (switch off, DB restore) or a legacy scan for an outcome' do
      refused = pdf!('refused-res.pdf', fin: '150091')
      legacy = pdf!('legacy-res.pdf', fin: '150092')
      PdfResults::ScanState.queue!(refused, {}, engine: 'profile', origin: 'auto')
      PdfResults::ScanState.refuse!(refused, 'automation_paused', 'paused')
      PdfResults::ScanState.start!(legacy, {})
      PdfResults::ScanState.fail!(legacy, 'no format')
      expect(reasons(%w[150091 150092])).to eq('refused-res.pdf' => nil, 'legacy-res.pdf' => nil)
    end

    it 'ignores anything but the PDFs of the season folder (hidden files, other extensions, other seasons)' do
      pdf!('a-res.pdf', fin: '150091')
      write_file('pdfs', '.hidden-res.pdf')
      write_file('pdfs', 'notes.txt')
      FileUtils.mkdir_p(File.join(data_dir, 'pdfs', '263'))
      File.write(File.join(data_dir, 'pdfs', '263', 'other-res.pdf'), '')
      expect(reasons(%w[150091]).keys).to eq(%w[a-res.pdf])
    end
  end

  describe 'the link and row rules' do
    it 'skips a PDF tied to no board row (no link, or a FIN event the board does not list)' do
      pdf!('nolink-res.pdf')
      pdf!('other-res.pdf', fin: '150777')
      result = verdicts(%w[150091])
      expect(result.map { |verdict| [verdict.name, verdict.reason, verdict.fin_event_id] })
        .to eq([['nolink-res.pdf', :unlinked, nil], ['other-res.pdf', :unlinked, '150777']])
    end

    it 'ties a PDF to its row through the crawled meeting JSON of the same base when the ledger has no link' do
      path = write_file('pdfs', '2026-11-08-meeting-res.pdf')
      write_json('results.done', '2026-11-08-meeting.json', lt2_hash(fin_id: '150091'))
      link!('150091')
      expect(verdicts(%w[150091]).map { |verdict| [verdict.pdf_path, verdict.fin_event_id, verdict.reason] })
        .to eq([[File.realpath(path), '150091', nil]])
    end

    it 'skips a meeting with results in the DB, a crawled results file, or archived results' do
      pdf!('db-res.pdf', fin: '150091')
      pdf!('mir-res.pdf', fin: '150092')
      pdf!('disk-res.pdf', fin: '150093')
      pdf!('done-res.pdf', fin: '150094')
      link!('150091', results_acquired: true)
      link!('150092', mir_count: 12)
      write_json('results.new', 'crawled.json', lt2_hash(fin_id: '150093', results: true))
      link!('150094')
      write_json('results.done', 'archived.json', lt2_hash(fin_id: '150094', results: true))
      expect(reasons(%w[150091 150092 150093 150094]))
        .to eq('db-res.pdf' => :results_in_db, 'mir-res.pdf' => :results_in_db, 'disk-res.pdf' => :results_on_disk, 'done-res.pdf' => :results_archived)
      expect(detections).to be_empty
    end

    it 'takes the PDF of a row whose results on disk are only a linked provider crawl (0.20.30: the PDF stays the source)' do
      pdf!('ficr-row.pdf', fin: '150095')
      write_json('results.new', 'ficr-lt4.json', { '_meta' => { 'fin_event_id' => '150095' } }.merge(lt4_hash(results: true))
                                                   .merge('meetingURL' => 'https://nuoto.ficr.it/#/NUO/x'))
      expect(board_rows(%w[150095]).first.state).to eq(:results_ready)
      expect(reasons(%w[150095])).to eq('ficr-row.pdf' => nil)
    end

    it 'takes the PDF of a row whose archived results are only a linked provider crawl (moved to results.done, not committed)' do
      pdf!('ficr-done.pdf', fin: '150096')
      link!('150096')
      write_json('results.done', 'ficr-lt4.json', { '_meta' => { 'fin_event_id' => '150096' } }.merge(lt4_hash(results: true))
                                                    .merge('meetingURL' => 'https://nuoto.ficr.it/#/NUO/x'))
      expect(reasons(%w[150096])).to eq('ficr-done.pdf' => nil)
    end

    it 'takes the rows the chain carries on by itself: a meeting without results, a header-only crawl, a link not crawled' do
      pdf!('structure-res.pdf', fin: '150091')
      pdf!('header-res.pdf', fin: '150092')
      pdf!('link-res.pdf', fin: '150093')
      link!('150091')
      write_json('results.new', 'header.json', lt2_hash(fin_id: '150092'))
      rows = board_rows(%w[150091 150092 150093])
      expect(rows.to_h { |row| [row.fin_event_id, row.state] })
        .to include('150091' => :structure_committed, '150092' => :crawled_no_manifest, '150093' => :link_not_crawled)
      result = planner(dry_run: true).evaluate(rows)
      expect(result.map(&:reason)).to eq([nil, nil, :budget])
    end

    it 'takes the PDF of a structure-only row in review (0.20.8), and skips a busy row' do
      pdf!('review-res.pdf', fin: '150091')
      pdf!('busy-res.pdf', fin: '150092')
      write_json('results.new', 'header.json', lt2_hash(fin_id: '150091'))
      write_json('results.new', 'header-phase1.json', { 'data' => {}, '_meta' => {} })
      activity_log.queue!('150092', kind: :crawl, origin: :auto)
      rows = board_rows(%w[150091 150092])
      expect(rows.first.state).to eq(:in_review)
      result = planner(dry_run: true).evaluate(rows)
      expect(result.map { |verdict| [verdict.name, verdict.reason] }).to eq([['review-res.pdf', nil], ['busy-res.pdf', :busy]])
    end

    it 'leaves a row in review of a source with results to the operator' do
      pdf!('review-res.pdf', fin: '150091')
      write_json('results.new', 'results.json', lt2_hash(fin_id: '150091', results: true))
      write_json('results.new', 'results-phase1.json', { 'data' => {}, '_meta' => {} })
      expect(reasons(%w[150091])).to eq('review-res.pdf' => :results_on_disk)
    end

    it 'queues one PDF per row in a pass (the next one of the same row is busy)' do
      pdf!('first-res.pdf', fin: '150091', age: 3.days)
      pdf!('second-res.pdf', fin: '150091', age: 1.day)
      expect(reasons(%w[150091])).to eq('first-res.pdf' => nil, 'second-res.pdf' => :busy)
      expect(scheduled.size).to eq(1)
    end
  end

  describe 'the budget' do
    it 'queues at most MAX_OUTSTANDING, oldest file first' do
      pdf!('a-res.pdf', fin: '150091', age: 1.day)
      pdf!('b-res.pdf', fin: '150092', age: 3.days)
      pdf!('c-res.pdf', fin: '150093', age: 2.days)
      result = verdicts(%w[150091 150092 150093])
      expect(result.map { |verdict| [verdict.name, verdict.reason] }).to eq([['b-res.pdf', nil], ['c-res.pdf', nil], ['a-res.pdf', :budget]])
      expect(scheduled.pluck(:fin_event_id)).to eq(%w[150092 150093])
      expect(described_class::MAX_OUTSTANDING).to eq(2)
    end

    it 'counts the automatic extractions already queued or running, not the operator ones' do
      auto = pdf!('auto-res.pdf', fin: '150091', age: 4.days)
      operator = pdf!('operator-res.pdf', fin: '150092', age: 3.days)
      pdf!('a-res.pdf', fin: '150093', age: 2.days)
      pdf!('b-res.pdf', fin: '150094', age: 1.day)
      PdfResults::ScanState.queue!(auto, {}, engine: 'profile', origin: 'auto')
      PdfResults::ScanState.queue!(operator, {}, engine: 'profile')
      expect(reasons(%w[150091 150092 150093 150094]))
        .to eq('auto-res.pdf' => :pending, 'operator-res.pdf' => :pending, 'a-res.pdf' => nil, 'b-res.pdf' => :budget)
    end

    it 'does not spend the budget on a PDF the Scheduler refuses' do
      pdf!('a-res.pdf', fin: '150091')
      allow(SeasonBoard::Scheduler).to receive(:pdf_extract!).and_return(false)
      expect(reasons(%w[150091])).to eq('a-res.pdf' => :refused)
      expect(Ops::Event.where(kind: described_class::QUEUED_EVENT)).to be_empty
    end

    it 'marks the state refused (no outcome) when the enqueue raises' do
      path = pdf!('a-res.pdf', fin: '150091')
      allow(SeasonBoard::Scheduler).to receive(:pdf_extract!).and_raise(ActiveRecord::StatementInvalid, 'locked')
      expect(reasons(%w[150091])).to eq('a-res.pdf' => :refused)
      state = PdfResults::ScanState.read(path)
      expect(state).to have_attributes(refused: 'enqueue_failed', extraction?: true)
      expect(described_class::PdfFolder.settled?(Pathname.new(path), state)).to be false
    end
  end

  describe 'an extraction by an older version of its layout profile' do
    let(:fin_profile) { instance_double(PdfResults::Profile, id: 'fin', version: 3) }

    before(:each) do
      allow(PdfResults::ProfileRegistry).to receive(:find).and_call_original
      allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_return(fin_profile)
    end

    # The LT4 a previous extraction of +pdf_name+ wrote in +folder+ with the profile 'fin' at +version+.
    def extraction!(pdf_name, fin:, version: 2, folder: 'results.new')
      lt4 = lt4_hash(fin_id: fin, results: true).merge('_meta' => { 'source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => version })
      write_json(folder, pdf_name.sub('.pdf', '-lt4.json'), lt4)
      path_for(folder, pdf_name.sub('.pdf', '-lt4.json'))
    end

    def edit!(lt4_path)
      PhaseFileManager.new(lt4_path.sub('.json', '-phase1.json')).write!(data: { 'meeting' => {} }, meta: {})
      DataFix::Pipeline.for(lt4_path, progress: Import::Progress::Null.new, actor: :operator).mark_edited!(1, action: 'spec_edit')
    end

    it 'extracts it again (forced, with rebuild) when no Data-Fix step holds edits, without detecting its profile again' do
      path = pdf!('a-res.pdf', fin: '150091')
      extracted!(path, status: :ok)
      extraction!('a-res.pdf', fin: '150091')
      expect(reasons(%w[150091])).to eq('a-res.pdf' => nil)
      expect(scheduled).to eq([{ season_id: 262, fin_event_id: '150091', pdf_path: path.to_s, force: true, rebuild: true }])
      expect(detections).to be_empty
      expect(Ops::Event.where(kind: described_class::QUEUED_EVENT).last.data).to include('profile' => 'fin', 'from_version' => 2, 'to_version' => 3)
    end

    it 'takes a meeting already in review' do
      pdf!('a-res.pdf', fin: '150091')
      lt4 = extraction!('a-res.pdf', fin: '150091')
      PhaseFileManager.new(lt4.sub('.json', '-phase1.json')).write!(data: { 'meeting' => {} }, meta: {})
      DataFix::Pipeline.for(lt4, progress: Import::Progress::Null.new, actor: :auto).send(:stamp_built!, 1)
      expect(reasons(%w[150091])).to eq('a-res.pdf' => nil)
    end

    it 'leaves a meeting with edited steps to the operator' do
      pdf!('a-res.pdf', fin: '150091')
      edit!(extraction!('a-res.pdf', fin: '150091'))
      expect(reasons(%w[150091])).to eq('a-res.pdf' => :profile_outdated_edited)
      expect(scheduled).to be_empty
    end

    it 'keeps the rule of an extraction by the current version, and of a committed one' do
      pdf!('a-res.pdf', fin: '150091')
      pdf!('b-res.pdf', fin: '150092')
      extraction!('a-res.pdf', fin: '150091', version: 3)
      extraction!('b-res.pdf', fin: '150092', folder: 'results.done')
      expect(reasons(%w[150091 150092])).to eq('a-res.pdf' => :lt4_exists, 'b-res.pdf' => :lt4_exists)
    end

    it 'never touches a meeting with results in the DB or another results source' do
      pdf!('db-res.pdf', fin: '150091')
      pdf!('disk-res.pdf', fin: '150092')
      extraction!('db-res.pdf', fin: '150091')
      extraction!('disk-res.pdf', fin: '150092')
      link!('150091', results_acquired: true)
      write_json('results.new', 'crawled.json', lt2_hash(fin_id: '150092', results: true))
      expect(reasons(%w[150091 150092])).to eq('db-res.pdf' => :results_in_db, 'disk-res.pdf' => :results_on_disk)
    end

    it 'never retries a re-extraction that failed' do
      path = pdf!('a-res.pdf', fin: '150091')
      extraction!('a-res.pdf', fin: '150091')
      extracted!(path, status: :failed)
      expect(reasons(%w[150091])).to eq('a-res.pdf' => :settled)
    end

    it 'spends the same budget' do
      %w[a b c].each_with_index do |letter, index|
        pdf!("#{letter}-res.pdf", fin: "15009#{index + 1}", age: (3 - index).days)
        extraction!("#{letter}-res.pdf", fin: "15009#{index + 1}")
      end
      expect(reasons(%w[150091 150092 150093])).to eq('a-res.pdf' => nil, 'b-res.pdf' => nil, 'c-res.pdf' => :budget)
    end
  end

  describe 'the profile detection (last, remembered)' do
    it 'skips a PDF no profile reads, and a PDF pdftotext cannot read' do
      pdf!('none-res.pdf', fin: '150091')
      pdf!('broken-res.pdf', fin: '150092')
      profile_for['none-res.pdf'] = nil
      profile_for['broken-res.pdf'] = PdfResults::Geometry::WordSource::Error.new('pdftotext failed')
      expect(reasons(%w[150091 150092])).to eq('none-res.pdf' => :no_profile, 'broken-res.pdf' => :unreadable)
      expect(scheduled).to be_empty
    end

    it 'runs at most MAX_DETECTIONS_PER_PASS detections per pass, and never twice for the same file and profiles' do
      %w[a b c].each_with_index { |name, index| pdf!("#{name}-res.pdf", fin: "15009#{index + 1}", age: (3 - index).days) }
      profile_for.merge!('a-res.pdf' => nil, 'b-res.pdf' => nil)
      expect(reasons(%w[150091 150092 150093])).to eq('a-res.pdf' => :no_profile, 'b-res.pdf' => :no_profile, 'c-res.pdf' => :detection_deferred)
      expect(detections).to eq(%w[a-res.pdf b-res.pdf])
      expect(reasons(%w[150091 150092 150093])).to eq('a-res.pdf' => :no_profile, 'b-res.pdf' => :no_profile, 'c-res.pdf' => nil)
      expect(detections).to eq(%w[a-res.pdf b-res.pdf c-res.pdf])
    end

    it 'detects again a newer copy of the file, and an unreadable PDF after DETECTION_RETRY_AFTER' do
      none = pdf!('none-res.pdf', fin: '150091')
      pdf!('broken-res.pdf', fin: '150092')
      profile_for.merge!('none-res.pdf' => nil, 'broken-res.pdf' => PdfResults::Geometry::WordSource::Error.new('boom'))
      verdicts(%w[150091 150092])
      verdicts(%w[150091 150092])
      expect(detections).to eq(%w[none-res.pdf broken-res.pdf])
      File.write(none, 'a newer copy')
      travel(described_class::DETECTION_RETRY_AFTER + 1.minute) { verdicts(%w[150091 150092]) }
      # (the rewritten copy is now the newest file: it comes last)
      expect(detections).to eq(%w[none-res.pdf broken-res.pdf broken-res.pdf none-res.pdf])
    end

    it 'detects again when the profile set changed (a profile saved since)' do
      pdf!('none-res.pdf', fin: '150091')
      profile_for['none-res.pdf'] = nil
      verdicts(%w[150091])
      profiles = PdfResults::ProfileRegistry.all
      allow(PdfResults::ProfileRegistry).to receive(:all).and_return(profiles + [instance_double(PdfResults::Profile, id: 'new', version: 1)])
      verdicts(%w[150091])
      expect(detections).to eq(%w[none-res.pdf none-res.pdf])
    end

    it 'runs only after every cheaper rule passed' do
      pdf!('a-res.pdf', fin: '150091')
      link!('150091', results_acquired: true)
      verdicts(%w[150091])
      expect(detections).to be_empty
    end
  end

  describe 'the event log' do
    it 'writes a final skip once per PDF content, with its reason; transient skips never' do
      pdf!('nolink-res.pdf', age: 3.days)
      pdf!('none-res.pdf', fin: '150091', age: 2.days)
      pdf!('db-res.pdf', fin: '150092', age: 1.day)
      link!('150092', results_acquired: true)
      profile_for['none-res.pdf'] = nil
      2.times { planner.call(board_rows(%w[150091 150092])) }
      expect(skip_events.map { |event| [event.subject_key, event.data['reason'], event.level] })
        .to eq([%w[nolink-res.pdf unlinked warning], %w[none-res.pdf no_profile warning]])
      expect(skip_events.first.data).to include('origin' => 'auto', 'message' => I18n.t('pipeline_automation.pdf_extract.reasons.unlinked'))
      expect(skip_events.first.link_path).to eq(Rails.application.routes.url_helpers.sources_pdf_path(path: 'pdfs/262/nolink-res.pdf'))
    end

    it 'writes a new event when the reason changes or the file is replaced' do
      path = pdf!('none-res.pdf', fin: '150091')
      profile_for['none-res.pdf'] = nil
      planner.call(board_rows(%w[150091]))
      extracted!(path, status: :no_profile)
      planner.call(board_rows(%w[150091]))
      expect(skip_events.map { |event| event.data['reason'] }).to eq(%w[no_profile settled])
      expect(skip_events.last.level).to eq('info')
    end
  end

  describe 'dry run' do
    it 'answers the same verdicts, queuing, remembering and recording nothing' do
      pdf!('a-res.pdf', fin: '150091', age: 2.days)
      pdf!('nolink-res.pdf', age: 1.day)
      before = Ops::Snapshot.count
      result = planner(dry_run: true).evaluate(board_rows(%w[150091]))
      expect(result.map { |verdict| [verdict.name, verdict.reason] }).to eq([['a-res.pdf', nil], ['nolink-res.pdf', :unlinked]])
      expect(result.first.detail).to eq('profile' => 'fin')
      expect(scheduled).to be_empty
      expect(Ops::Snapshot.count).to eq(before)
      expect(Ops::Event.where(kind: [described_class::QUEUED_EVENT, described_class::SKIP_EVENT])).to be_empty
    end

    it 'runs no detection with detect: false' do
      pdf!('a-res.pdf', fin: '150091')
      expect(reasons(%w[150091], dry_run: true, detect: false)).to eq('a-res.pdf' => :detection_deferred)
      expect(detections).to be_empty
    end
  end

  describe 'SeasonBoard::PipelinePlanner (the step in the pass)' do
    let(:run) { instance_double(Ops::PipelineRun, present?: true) }

    def pass(fins)
      builder = SeasonBoard::Builder.new(season:, rows: fins.map { |fin| fin_row(fin) }, disk_index: SeasonBoard::DiskIndex.new(season_id: 262, data_dir:),
                                         db_index:, activity_log:, today: Date.new(2026, 11, 12))
      SeasonBoard::PipelinePlanner.new(season:, builder:, activity_log:, extract_preflight: -> {}).call
    end

    before(:each) do
      allow(SeasonBoard::Snapshot).to receive(:build!) { |_season, builder:| builder.call }
      allow(SeasonBoard::Scheduler).to receive_messages(prepare!: run, extract!: true)
      allow(PdfResults::Extraction).to receive(:new).and_wrap_original do |original, **args|
        original.call(**args).tap { |extraction| allow(extraction).to receive(:detected_profile_id).and_return('fin') }
      end
    end

    it 'never builds the step with the switch off' do
      DataFix::Automation.store!(:auto_pdf_extract, false)
      pdf!('a-res.pdf', fin: '150091')
      allow(described_class).to receive(:new).and_call_original
      expect(pass(%w[150091]).pdf_extractions).to eq([])
      expect(described_class).not_to have_received(:new)
      expect(scheduled).to be_empty
    end

    it 'queues the PDF of a header-only crawl, and does not prepare that row in the same pass' do
      pdf!('2026-11-08-meeting-res.pdf', fin: '150091')
      write_json('results.new', 'header.json', lt2_hash(fin_id: '150091'))
      plan = pass(%w[150091])
      expect(plan.pdf_extractions).to eq(%w[150091])
      expect(plan.prepares).to eq([])
      expect(plan).to be_queued
      expect(SeasonBoard::Scheduler).not_to have_received(:prepare!)
    end

    it 'prepares the LT4 written by the extraction (pdf_profile) up to phase 5 on the next pass, never extracting it again' do
      pdf!('2026-11-08-meeting-res.pdf', fin: '150091')
      lt4 = lt4_hash(fin_id: '150091', results: true).merge('_meta' => { 'source' => PdfResults::Lt4Writer::SOURCE })
      source = write_json('results.new', '2026-11-08-meeting-res-lt4.json', lt4)
      calls = []
      allow(SeasonBoard::Scheduler).to receive(:prepare!) { |**args| (calls << args) && run }
      plan = pass(%w[150091])
      expect(plan.pdf_extractions).to eq([])
      expect(plan.prepares).to eq(%w[150091])
      expect(calls).to eq([{ season_id: 262, source_path: source, origin: :auto, fin_event_id: '150091', up_to: 5, mode: 'prepare', phases: nil }])
      expect(scheduled).to be_empty
    end

    it 'keeps the pass going when the step raises' do
      pdf!('a-res.pdf', fin: '150091')
      write_json('results.new', 'crawled.json', lt2_hash(fin_id: '150092', results: true))
      allow_any_instance_of(described_class).to receive(:call).and_raise(RuntimeError, 'boom') # rubocop:disable RSpec/AnyInstance
      expect(pass(%w[150091 150092]).prepares).to eq(%w[150092])
    end
  end
end
