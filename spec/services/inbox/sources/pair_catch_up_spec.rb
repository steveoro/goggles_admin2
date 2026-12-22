# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'
require_relative '../../season_board/disk_fixtures'

# (0.20.53) The "Needs you" item of a year pair holding waiting sources outside the board season: the summary of the
# catch-up the board button runs.
RSpec.describe Inbox::Sources::PairCatchUp do
  include SeasonBoardDiskFixtures

  let(:data_dir) { Dir.mktmpdir('inbox-pair') }
  let(:board) { season_of('MASFIN', '2034-10-01', '2035-09-30') }
  let(:past) { season_of('MASFIN', '2032-10-01', '2033-09-30') }
  let(:context) do
    Inbox::Context.new(season: board, board_snapshot: nil, now: Time.current, ops_available: true, api_url: 'http://localhost:8081',
                       data_dir:)
  end
  let(:items) { described_class.new.items(context) }

  after(:each) { FileUtils.remove_entry(data_dir) }

  def season_of(code, from, to)
    FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date: Date.parse(from), end_date: Date.parse(to))
  end

  def write_source(season, name, hash)
    path = File.join(data_dir, 'results.new', season.id.to_s, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(hash))
    path
  end

  # Pipeline facts of a prepared source with five verdicts in +stage+.
  def facts(base, stage)
    SeasonBoard::PipelineIndex::Facts.new(
      source_id: nil, base:, source_path: nil, stage:, stage_reason: nil, review_phase: 2, review_count: 1, new_teams: 0, new_swimmers: 0,
      held: false, preparing: false, verdict_count: 5, fresh: true, edited_recorded: false, stale_phases: [], db_behind: false,
      collision_bases: [], last_run: nil, failed: false, source_changed: false, failed_phase: nil, failed_message: nil, highest_phase: 2
    )
  end

  it 'lists one item per pair with waiting sources outside the board season, linking to the board pair', :aggregate_failures do
    %w[Ready Review Waiting].each { |name| write_source(past, "#{name}-Trophy-lt4.json", lt4_hash(results: true)) }
    write_source(past, 'Manifest-lt4.json', lt4_hash(meeting_only: true))
    stages = { 'Ready-Trophy' => 'ready_to_commit', 'Review-Trophy' => 'needs_review' }
    index = instance_double(SeasonBoard::PipelineIndex)
    allow(index).to receive(:for_entry) do |entry|
      base = SeasonBoard::PipelineIndex.active_source(entry)&.base
      stages[base] && facts(base, stages[base])
    end
    allow(SeasonBoard::PipelineIndex).to receive(:new).with(season_id: past.id).and_return(index)

    expect(items.size).to eq(1)
    expect(items.first).to have_attributes(key: 'pair_catch_up:2032', band: :review, kind: :pair_catch_up, count: 3,
                                           title: I18n.t('inbox.pair_catch_up.title', pair: '2032/2033'))
    expect(items.first.detail).to eq([I18n.t('inbox.pair_catch_up.waiting', count: 3), I18n.t('inbox.pair_catch_up.ready', count: 1),
                                      I18n.t('inbox.pair_catch_up.review', count: 1)].join(' · '))
    expect(items.first.action.path).to eq(Rails.application.routes.url_helpers.season_board_path(year: 2032))
    expect(described_class.covers?(File.join(data_dir, 'results.new', past.id.to_s, 'Review-Trophy-lt4.json'), past.id, context)).to be true
  end

  # (0.20.53 final review I3) a re-import (already in the DB) leaves the pair item, a source waiting for its turn is no review
  it 'leaves out the sources already in the DB and counts as reviews only the decisions of the operator', :aggregate_failures do
    imported = write_source(past, 'Imported-Trophy-lt4.json', lt4_hash(results: true))
    %w[Turn Waiting].each { |name| write_source(past, "#{name}-Trophy-lt4.json", lt4_hash(results: true)) }
    stop = Ops::PipelineRun.new(status: 'refused', error: 'already_imported', finished_at: 1.hour.ago)
    by_base = { 'Imported-Trophy' => facts('Imported-Trophy', 'needs_review').with(highest_phase: 1, last_run: stop),
                'Turn-Trophy' => facts('Turn-Trophy', 'needs_review').with(review_phase: 5, highest_phase: 4) }
    index = instance_double(SeasonBoard::PipelineIndex)
    allow(index).to receive(:for_entry) { |entry| by_base[SeasonBoard::PipelineIndex.active_source(entry)&.base] }
    allow(SeasonBoard::PipelineIndex).to receive(:new).with(season_id: past.id).and_return(index)

    expect(items.first).to have_attributes(count: 2, detail: I18n.t('inbox.pair_catch_up.waiting', count: 2))
    expect(described_class.covers?(imported, past.id, context)).to be false
  end

  # (0.20.53 final review M4) one "Needs you" render scans each season once, for the items and for DataFixSessions
  it 'scans each past season once per render' do
    path = write_source(past, 'Waiting-Trophy-lt4.json', lt4_hash(results: true))
    allow(SeasonBoard::CatchUp::SeasonScan).to receive(:new).and_call_original
    described_class.new.items(context)
    2.times { described_class.covers?(path, past.id, context) }
    expect(SeasonBoard::CatchUp::SeasonScan).to have_received(:new).once
  end

  it 'lists nothing for the sources of the board season' do
    write_source(board, 'Current-Trophy-lt4.json', lt4_hash(results: true))
    expect(items).to be_empty
    expect(described_class.covers?(File.join(data_dir, 'results.new', board.id.to_s, 'Current-Trophy-lt4.json'), board.id, context)).to be false
  end

  it 'lists and covers nothing without a board season', :aggregate_failures do
    path = write_source(past, 'Waiting-Trophy-lt4.json', lt4_hash(results: true))
    no_board = Inbox::Context.new(season: nil, board_snapshot: nil, ops_available: true, api_url: 'http://localhost:8081', data_dir:)
    expect(described_class.new.items(no_board)).to be_empty
    expect(described_class.covers?(path, past.id, no_board)).to be false
  end

  it 'lists nothing without waiting sources', :aggregate_failures do
    write_source(past, 'Manifest-lt4.json', lt4_hash(meeting_only: true))
    FileUtils.mkdir_p(File.join(data_dir, 'results.new', 'misc'))
    expect(items).to be_empty
    expect(described_class.covers?(File.join(data_dir, 'results.new', past.id.to_s, 'Manifest-lt4.json'), past.id, context)).to be false
  end
end
