# frozen_string_literal: true

require 'rails_helper'
require_relative 'board_rows'

RSpec.describe SeasonBoard::ResultsCheck do
  include SeasonBoardRows

  let(:today) { Date.new(2026, 12, 9) }

  def source(results:, provider: nil)
    SeasonBoard::DiskIndex::Source.new(base: 'b', lt2_path: '/x/b.json', lt4_path: nil, has_results: results, meeting_only: false,
                                       phase: nil, phase_paths: {}, mtime: Time.current, provider:)
  end

  def entry_with(*sources)
    SeasonBoard::DiskIndex::Entry.new('150115').tap { |entry| entry.sources.concat(sources) }
  end

  describe '.eligible?' do
    described_class::CHECK_STATES.each do |state|
      it "takes a past #{state} row without results" do
        expect(described_class.eligible?(board_row(fin_event_id: '150115', state:, last_date: today - 1), today)).to be(true)
      end
    end

    %i[cancelled sql_pending results_ready committed_with_results archived_unlinked link_not_crawled not_linked].each do |state|
      it "never takes a #{state} row" do
        expect(described_class.eligible?(board_row(fin_event_id: '150115', state:, last_date: today - 1), today)).to be(false)
      end
    end

    it 'waits for the end of the meeting' do
      expect(described_class.eligible?(board_row(fin_event_id: '1', state: :ready_to_commit, last_date: today), today)).to be(false)
      expect(described_class.eligible?(board_row(fin_event_id: '1', state: :ready_to_commit, last_date: nil), today)).to be(false)
    end

    it 'needs a FIN id and a link' do
      expect(described_class.eligible?(board_row(fin_event_id: nil, state: :in_review, last_date: today - 2), today)).to be(false)
      expect(described_class.eligible?(board_row(fin_event_id: '1', state: :in_review, last_date: today - 2, url: ''), today)).to be(false)
    end

    it 'skips a row with results in the DB or on disk' do
      with_db_results = board_row(fin_event_id: '1', state: :structure_committed, last_date: today - 2).with(mir_count: 3)
      with_disk_results = board_row(fin_event_id: '1', state: :in_review, last_date: today - 2).with(disk_entry: entry_with(source(results: true)))
      structure_only = board_row(fin_event_id: '1', state: :in_review, last_date: today - 2).with(disk_entry: entry_with(source(results: false)))
      expect(described_class.eligible?(with_db_results, today)).to be(false)
      expect(described_class.eligible?(with_disk_results, today)).to be(false)
      expect(described_class.eligible?(structure_only, today)).to be(true)
    end

    it 'keeps checking a row whose results on disk are only a linked provider crawl (FICR, Go&Swim; 0.20.30)', :aggregate_failures do
      crawl = entry_with(source(results: true, provider: 'ficr'))
      expect(described_class.eligible?(board_row(fin_event_id: '1', state: :results_ready, last_date: today - 2).with(disk_entry: crawl), today)).to be(true)
      expect(described_class.eligible?(board_row(fin_event_id: '1', state: :in_review, last_date: today - 2).with(disk_entry: crawl), today)).to be(true)
      both = entry_with(source(results: true, provider: 'ficr'), source(results: true, provider: 'fin_meeting'))
      expect(described_class.eligible?(board_row(fin_event_id: '1', state: :results_ready, last_date: today - 2).with(disk_entry: both), today)).to be(false)
    end

    it "takes a row FIN removed from the summary page only while the 'Eventi' calendar still lists it" do
      removed = board_row(fin_event_id: '1', state: :structure_committed, last_date: today - 2, flags: [:removed_from_fin])
      expect(described_class.eligible?(removed, today)).to be(false)
      expect(described_class.eligible?(removed.with(flags: %i[removed_from_fin eventi_listed]), today)).to be(true)
    end
  end

  describe '.interval' do
    it 'is 6 hours during the 7 days after the meeting, then 20 hours' do
      expect(described_class.interval(board_row(fin_event_id: '1', state: :in_review, last_date: today - 1), today)).to eq(6.hours)
      expect(described_class.interval(board_row(fin_event_id: '1', state: :in_review, last_date: today - 7), today)).to eq(6.hours)
      expect(described_class.interval(board_row(fin_event_id: '1', state: :in_review, last_date: today - 8), today)).to eq(20.hours)
    end
  end
end
