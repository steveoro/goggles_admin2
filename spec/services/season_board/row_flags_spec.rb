# frozen_string_literal: true

require 'rails_helper'

# (Disk-related flags are also covered, with real fixtures, in builder_spec.rb)
RSpec.describe SeasonBoard::RowFlags do
  subject(:row_flags) { described_class.new(season:, db_index:) }

  let(:season) { FactoryBot.build_stubbed(:season, begin_date: Date.new(2026, 10, 1), end_date: Date.new(2027, 9, 30)) }
  let(:db_index) { instance_double(SeasonBoard::DbIndex, duplicate_fin_event_ids: ['150091']) }
  let(:no_activity) { { crawl: nil, extract: nil } }

  # links: calendar, meeting, disk
  def facts(date: '08/11', fin_event_id: '150092', **links)
    SeasonBoard::StateResolver::Facts.new(
      row: {}, fin_event_id:, row_date: SeasonBoard::RowDate.parse(date, '2026'), calendar: nil, meeting: nil, disk: nil, **links
    )
  end

  def entry(status, kind: :crawl)
    SeasonBoard::ActivityLog::Entry.new(fin_event_id: '150092', kind:, origin: :auto, status:, queued_at: Time.current,
                                        started_at: nil, finished_at: nil, url: nil, message: nil)
  end

  it 'returns no flags for a plain row' do
    expect(row_flags.call(facts, :link_not_crawled, no_activity, false)).to eq([])
  end

  it 'flags busy & failed attempts' do
    activity = { crawl: entry(:failed), extract: entry(:failed, kind: :extract) }
    expect(row_flags.call(facts, :link_not_crawled, activity, true)).to eq(%i[busy crawl_failed extract_failed])
  end

  it 'flags a failed automatic result-PDF extraction (P11b, the pdf marker) apart from a failed manifest extraction' do
    pdf_entry = entry(:failed, kind: :extract).with(pdf: 'pdfs/262/m-res.pdf')
    expect(row_flags.call(facts, :structure_committed, { crawl: nil, extract: pdf_entry }, false)).to eq([:pdf_extract_failed])
    expect(row_flags.call(facts, :structure_committed, { crawl: nil, extract: pdf_entry.with(status: :done) }, false)).to eq([])
    expect(described_class.tooltip(:pdf_extract_failed, nil)).to eq(I18n.t('season_board.flag_tooltips.pdf_extract_failed'))
  end

  it 'flags dates outside the season & unparsable dates' do
    expect(row_flags.call(facts(date: '20/09'), :not_linked, no_activity, false)).to eq([:outside_season])
    expect(row_flags.call(facts(date: '??'), :not_linked, no_activity, false)).to eq([:unparsable_date])
  end

  it 'flags a link adopted from the FIN Eventi calendar (:link_adopted)' do
    expect(row_flags.call(facts, :link_not_crawled, no_activity, false, link_adopted: true)).to eq([:link_adopted])
    expect(row_flags.call(facts, :link_not_crawled, { crawl: entry(:failed), extract: nil }, true, link_adopted: true))
      .to eq(%i[busy crawl_failed link_adopted])
  end

  it 'flags a row FIN removed from the page (:removed_from_fin, 0.10.103, last in FLAGS order), with a tooltip' do
    expect(row_flags.call(facts, :structure_committed, no_activity, false, removed: true)).to eq([:removed_from_fin])
    expect(row_flags.call(facts, :structure_committed, no_activity, false)).to eq([])
    expect(described_class::FLAGS.last(7)).to eq(%i[link_adopted removed_from_fin eventi_listed results_arrived crawl_fallback crawl_offered pdf_turned_good])
    expect(described_class.tooltip(:removed_from_fin, nil)).to include('Riepilogo Eventi')
    expect(I18n.t('season_board.flags.removed_from_fin', locale: :en)).to eq('removed from FIN')
  end

  it "flags a removed row the 'Eventi' calendar still lists (:eventi_listed, 0.20.8), never a row still on the page" do
    expect(row_flags.call(facts, :structure_committed, no_activity, false, removed: true, eventi_listed: true))
      .to eq(%i[removed_from_fin eventi_listed])
    expect(row_flags.call(facts, :structure_committed, no_activity, false, eventi_listed: true)).to eq([])
    expect(described_class.tooltip(:eventi_listed, nil)).to include('Eventi')
  end

  # 0.20.31 (DataFix::SourceChoice on the disk entry, set by the Builder)
  describe 'the source rule of a row holding a linked provider crawl' do
    def choice(source, reason) = DataFix::SourceChoice::Choice.new(source:, reason:, pdf_path: nil, crawl_path: '/x/ficr-lt4.json', provider: 'ficr')

    def disk(choice) = SeasonBoard::DiskIndex::Entry.new('150092').tap { |entry| entry.source_choice = choice }

    it 'flags the crawl standing in (:crawl_fallback) and the crawl offered, not chosen (:crawl_offered), with tooltips' do
      expect(row_flags.call(facts(disk: disk(choice(:crawl, :pdf_errors))), :results_ready, no_activity, false)).to eq([:crawl_fallback])
      expect(row_flags.call(facts(disk: disk(choice(:none, :pdf_unread))), :results_ready, no_activity, false)).to eq([:crawl_offered])
      expect(row_flags.call(facts(disk: disk(choice(:pdf, :pdf_ok))), :results_ready, no_activity, false)).to eq([])
      expect(described_class.tooltip(:crawl_offered, nil)).to include('PDF')
    end

    it 'flags a PDF turning good while the crawl is in review (:pdf_turned_good), not :results_arrived' do
      candidate = SeasonBoard::ResultsHandover::Candidate.new(kind: :pdf_good, review: nil, results: nil)
      allow(SeasonBoard::ResultsHandover).to receive(:candidate).and_return(candidate)
      expect(row_flags.call(facts(disk: disk(choice(:pdf, :pdf_ok))), :needs_review, no_activity, false)).to eq([:pdf_turned_good])
    end
  end

  it 'flags a structure-only review whose results are on disk (:results_arrived, 0.20.9), without :newer_crawl' do
    candidate = SeasonBoard::ResultsHandover::Candidate.new(kind: :same_base, review: nil, results: nil)
    allow(SeasonBoard::ResultsHandover).to receive(:candidate).and_return(candidate)
    allow(SeasonBoard::PipelineIndex).to receive(:active_source).and_raise(Errno::ENOENT) # (never asked: :newer_crawl is not checked)
    expect(row_flags.call(facts, :ready_to_commit, no_activity, false)).to eq([:results_arrived])
    expect(SeasonBoard::PipelineIndex).not_to have_received(:active_source)
    expect(I18n.t('season_board.flag_tooltips.results_arrived', locale: :en)).to include('Switch to the results')
  end

  it 'flags duplicated calendars & calendars pointing to a missing meeting' do
    calendar = instance_double(SeasonBoard::DbIndex::CalendarInfo, meeting_id: 42)
    expect(row_flags.call(facts(fin_event_id: '150091', calendar:), :link_not_crawled, no_activity, false))
      .to eq(%i[missing_meeting duplicate_calendar])
    expect(row_flags.duplicate_fin_event_ids).to eq(Set['150091'])
  end
end
