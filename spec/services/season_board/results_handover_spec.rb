# frozen_string_literal: true

require 'rails_helper'
require_relative 'disk_fixtures'

# 0.20.9: a source with results replaces the structure-only review of the same meeting (temporary data dir, real board
# build, ops test DB).
RSpec.describe SeasonBoard::ResultsHandover do
  include SeasonBoardDiskFixtures

  let(:data_dir) { File.realpath(Dir.mktmpdir('results-handover')) }
  let(:season) { FactoryBot.build_stubbed(:season, id: 262, begin_date: Date.new(2026, 9, 1), end_date: Date.new(2027, 8, 31)) }
  let(:activity_log) { SeasonBoard::ActivityLog.new(path: File.join(data_dir, 'season-board.json')) }
  let(:meeting) { nil }
  let(:db_index) do
    calendar = meeting && SeasonBoard::DbIndex::CalendarInfo.new(
      id: 1700, fin_event_id: fin_id, meeting_id: meeting.id, meeting_code: 'm', meeting_name: 'M', meeting_place: 'X', scheduled_date: '8',
      year: '2026', month: 'Nov', cancelled: false, results_link: nil, meeting:
    )
    instance_double(SeasonBoard::DbIndex, duplicate_fin_event_ids: [], orphans: [], calendar_for: calendar)
  end
  let(:fin_id) { '150115' }
  let(:fin_row) do
    { 'year' => '2026', 'date' => '08/11', 'name' => 'Campionato invernale', 'place' => 'Riccione', 'url' => results_url(fin_id), 'info' => '',
      'key' => '2026 | 08/11 | Campionato invernale' }
  end

  after(:each) { FileUtils.rm_rf(data_dir) }

  def board_row
    SeasonBoard::Builder.new(season:, rows: [fin_row], disk_index: SeasonBoard::DiskIndex.new(season_id: 262, data_dir:), db_index:, activity_log:,
                             today: Date.new(2026, 11, 12)).call.rows.first
  end

  def handover(**options) = described_class.new(season_id: 262, data_dir:).call(board_row, origin: :auto, **options)

  # The review of a header-only crawl 'old' (LT2 + result-free working copy + steps 1-5, stamped as built unless
  # +stamped+ is false: unstamped files count as edited), files dated an hour ago.
  def header_review!(stamped: true)
    write_json('results.new', 'old.json', lt2_hash(fin_id:))
    lt4 = write_json('results.new', 'old-lt4.json', lt4_hash(fin_id:))
    write_steps!(lt4, stamped:)
    Dir.glob(File.join(File.dirname(lt4), 'old*')).each { |path| File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, path) }
    lt4
  end

  def write_steps!(lt4, stamped:)
    (1..5).each { |phase| PhaseFileManager.new(lt4.sub('.json', "-phase#{phase}.json")).write!(data: { 'teams' => [], 'swimmers' => [] }, meta: {}) }
    pipe = DataFix::Pipeline.for(lt4, progress: Import::Progress::Null.new, actor: :auto)
    (1..5).each { |phase| pipe.send(:stamp_built!, phase) } if stamped
  end

  def results_dir = File.dirname(path_for('results.new', 'x.json'))
  def results_new_files = Dir.children(results_dir).sort
  def backup_files(outcome) = Dir.children(File.join(data_dir, outcome.backup_dir)).sort

  describe '.candidate' do
    def candidate = described_class.candidate(board_row.disk_entry, board_row)

    it 'is nil for a structure-only review without results anywhere' do
      header_review!
      expect(candidate).to be_nil
    end

    it 'is :new_base when another source of the FIN id carries results (a renamed meeting, an extracted result PDF)' do
      header_review!
      write_json('results.new', 'renamed.json', lt2_hash(fin_id:, results: true))
      expect(candidate).to have_attributes(kind: :new_base, review: have_attributes(base: 'old'), results: have_attributes(base: 'renamed'))
    end

    it 'is :same_base when the crawl rewrote the LT2 with results after the working copy' do
      header_review!
      write_json('results.new', 'old.json', lt2_hash(fin_id:, results: true))
      expect(candidate).to have_attributes(kind: :same_base, review: have_attributes(base: 'old'))
    end

    it 'is nil when the working copy itself carries results (a results review), or the newer LT2 has none' do
      lt4 = header_review!
      write_json('results.new', 'old.json', lt2_hash(fin_id:))
      expect(candidate).to be_nil
      File.write(lt4, JSON.generate(lt4_hash(fin_id:, results: true)))
      File.utime(2.hours.ago.to_time, 2.hours.ago.to_time, lt4)
      write_json('results.new', 'old.json', lt2_hash(fin_id:, results: true))
      expect(candidate).to be_nil
    end

    context 'with a local meeting that has results' do
      let(:meeting) do
        SeasonBoard::DbIndex::MeetingInfo.new(id: 9, code: 'm', description: 'M', header_date: nil, cancelled: false, results_acquired: false, manifest: false,
                                              mir_count: 3, mrr_count: 0)
      end

      it 'is nil' do
        header_review!
        write_json('results.new', 'renamed.json', lt2_hash(fin_id:, results: true))
        expect(candidate).to be_nil
      end
    end
  end

  describe '#call' do
    it 'hands a new base over: steps invalidated, the old files moved to the backup folder, the results source left alone' do
      header_review!
      write_json('results.new', 'renamed.json', lt2_hash(fin_id:, results: true))
      outcome = handover
      expect(outcome).to have_attributes(status: :done, moves: 7, backup_dir: start_with('results.backup/262/handover-'))
      expect(results_new_files).to eq(['renamed.json'])
      expect(backup_files(outcome)).to eq(%w[MOVES.txt old-lt4-phase1.orig.json old-lt4-phase2.orig.json old-lt4-phase3.orig.json old-lt4-phase4.orig.json
                                             old-lt4-phase5.orig.json old-lt4.json old.json])
      expect(File.readlines(File.join(data_dir, outcome.backup_dir, 'MOVES.txt')).size).to eq(7)
      expect(board_row).to have_attributes(state: :results_ready, flags: [])
    end

    it 'records the handover in the event log' do
      header_review!
      write_json('results.new', 'renamed.json', lt2_hash(fin_id:, results: true))
      handover
      event = Ops::Event.where(kind: described_class::EVENT_KIND).last
      expect(event).to have_attributes(actor: 'job', season_id: 262, subject_key: fin_id)
      expect(event.data).to include('origin' => 'auto', 'kind' => 'new_base', 'review' => 'old-lt4.json', 'results' => 'renamed.json', 'moves' => 7)
    end

    it 'hands the same base over: the working copy moves, the LT2 with results stays for the next prepare' do
      header_review!
      write_json('results.new', 'old.json', lt2_hash(fin_id:, results: true))
      outcome = handover
      expect(outcome).to have_attributes(status: :done, moves: 6)
      expect(results_new_files).to eq(['old.json'])
      expect(backup_files(outcome)).to include('old-lt4.json')
      expect(backup_files(outcome)).not_to include('old.json')
      expect(board_row.state).to eq(:results_ready)
    end

    it 'never touches edited steps unless forced; forced, they go to the backup folder too' do
      header_review!(stamped: false)
      write_json('results.new', 'renamed.json', lt2_hash(fin_id:, results: true))
      before = results_new_files
      expect(handover).to have_attributes(status: :skipped, reason: :edited)
      expect(results_new_files).to eq(before)
      outcome = described_class.new(season_id: 262, data_dir:).call(board_row, origin: :manual, user_id: 1, force: true)
      expect(outcome).to have_attributes(status: :done, moves: 7)
      expect(results_new_files).to eq(['renamed.json'])
    end

    it 'skips a busy row, a row with nothing to hand over, and a source whose build lease another job holds' do
      header_review!
      expect(handover).to have_attributes(status: :skipped, reason: :nothing)
      write_json('results.new', 'renamed.json', lt2_hash(fin_id:, results: true))
      activity_log.queue!(fin_id, kind: :crawl, origin: :auto)
      expect(handover).to have_attributes(status: :skipped, reason: :busy)
      activity_log.finish!(fin_id, kind: :crawl, status: :done)
      allow_any_instance_of(DataFix::Pipeline).to receive(:invalidate!).and_return({ refused: true, leased: true }) # rubocop:disable RSpec/AnyInstance
      expect(handover).to have_attributes(status: :skipped, reason: :leased)
      expect(results_new_files).to include('old-lt4.json', 'old.json')
    end
  end

  # 0.20.31: the result PDF reads well while the linked provider crawl that stood in for it is in review.
  describe 'a PDF turning good' do
    # The crawl in review (steps 1-5 built; +stamped+ false: edited), files dated an hour ago.
    def crawl_review!(stamped: true)
      crawl = { '_meta' => { 'fin_event_id' => fin_id } }.merge(lt4_hash(results: true)).merge('meetingURL' => 'https://nuoto.ficr.it/#/NUO/x')
      lt4 = write_json('results.new', 'ficr-lt4.json', crawl)
      write_steps!(lt4, stamped:)
      File.write(lt4.sub('.json', '-phase2.orig.json'), '{}')
      Dir.glob(File.join(File.dirname(lt4), 'ficr*')).each { |path| File.utime(1.hour.ago.to_time, 1.hour.ago.to_time, path) }
      lt4
    end

    # The result PDF of the row read well (its LT4 written).
    def pdf_read_well!
      pdf = File.realpath(write_file('pdfs', 'm-res.pdf'))
      write_json('pdfs', 'downloads.json', { 'version' => 1, 'files' => { 'm-res.pdf' => { 'meetingURL' => results_url(fin_id) } } })
      write_json('results.new', 'm-res-lt4.json', lt4_hash(fin_id:, results: true))
      PdfResults::ScanState.start!(pdf, {}, engine: 'profile')
      PdfResults::ScanState.finish_extraction!(pdf, PdfResults::Extraction::Result.new(status: :ok, message: 'm', lt4_path: nil, profile_id: 'fin',
                                                                                       report: { 'errors' => 0 }))
    end

    it 'is a :pdf_good candidate only once the PDF reads well' do
      crawl_review!
      expect(described_class.candidate(board_row.disk_entry, board_row)).to be_nil
      pdf_read_well!
      expect(described_class.candidate(board_row.disk_entry, board_row))
        .to have_attributes(kind: :pdf_good, review: have_attributes(base: 'ficr'), results: have_attributes(base: 'm-res'))
    end

    it 'is no candidate while the PDF reading has an unknown error count (an LT4 without its extraction: final review I1)' do
      crawl_review!
      write_file('pdfs', 'm-res.pdf')
      write_json('pdfs', 'downloads.json', { 'version' => 1, 'files' => { 'm-res.pdf' => { 'meetingURL' => results_url(fin_id) } } })
      write_json('results.new', 'm-res-lt4.json', lt4_hash(fin_id:, results: true))
      expect(board_row.disk_entry.source_choice).to have_attributes(source: :pdf, pdf_checked: false)
      expect(described_class.candidate(board_row.disk_entry, board_row)).to be_nil
    end

    it 'discards the steps of the crawl and keeps the crawl itself, as the fallback' do
      crawl_review!
      pdf_read_well!
      outcome = handover
      expect(outcome).to be_done
      expect(results_new_files).to eq(%w[ficr-lt4.json m-res-lt4.json])
      expect(backup_files(outcome)).to include('ficr-lt4-phase2.orig.json')
      expect(board_row).to have_attributes(state: :results_ready, next_action: have_attributes(params: include(file_path: end_with('m-res-lt4.json'))))
    end

    it 'leaves edited steps of the crawl to the operator (Switch to the PDF forces it)' do
      crawl_review!(stamped: false)
      pdf_read_well!
      expect(handover).to have_attributes(status: :skipped, reason: :edited)
      expect(handover(force: true)).to be_done
    end
  end
end
