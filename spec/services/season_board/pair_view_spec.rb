# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) The rows of a year pair: the board's FIN season rows (when the pair is the current one) with the rows of the
# other seasons slotted in by date, their status counts and filters.
RSpec.describe SeasonBoard::PairView, type: :service do
  let(:today) { Date.new(2026, 12, 21) }
  let(:board_row_class) { Struct.new(:key, :state, :first_date, :last_date) }
  let(:board) { Struct.new(:rows).new(board_rows) }
  let(:board_rows) do
    [board_row_class.new('b1', :committed_with_results, Date.new(2026, 10, 4), Date.new(2026, 10, 4)),
     board_row_class.new('b2', :needs_review, Date.new(2026, 11, 8), Date.new(2026, 11, 8)),
     board_row_class.new('b3', :not_linked, Date.new(2026, 12, 6), Date.new(2026, 12, 6)),
     board_row_class.new('b4', :link_not_crawled, Date.new(2027, 2, 14), Date.new(2027, 2, 14))]
  end

  def season_row(key, date, status, kind: :calendar)
    SeasonBoard::SeasonRow.new(season_id: 253, season_type_code: 'MASLEN', kind:, key:, date:, name: key, status:)
  end

  def view(season_rows, board: self.board) = described_class.new(year: 2026, board:, season_rows:, today:)

  def filters(**attrs) = SeasonBoard::Filters.new(state: nil, show_unlinked: true, show_done: true).with(**attrs)

  def keys(entries) = entries.map { |entry| entry.row.key }

  it 'slots a season row between the board rows by date and keeps the board rows in their order' do
    rows = [season_row('len', Date.new(2026, 8, 20), :missing), season_row('fina', Date.new(2026, 11, 20), :upcoming)]
    expect(keys(view(rows).entries)).to eq(%w[len b1 b2 fina b3 b4])
  end

  it 'puts the undated season rows last' do
    rows = [season_row('src', nil, :pending, kind: :source), season_row('len', Date.new(2027, 6, 1), :upcoming)]
    expect(keys(view(rows).entries)).to eq(%w[b1 b2 b3 b4 len src])
  end

  it 'orders the rows of a pair without the board by date, the undated ones last', :aggregate_failures do
    rows = [season_row('b', Date.new(2024, 3, 1), :in), season_row('src', nil, :pending, kind: :source), season_row('a', Date.new(2023, 11, 5), :missing)]
    pair = view(rows, board: nil)
    expect(keys(pair.entries)).to eq(%w[a b src])
    expect(pair).not_to be_current
    expect(view(rows)).to be_current
  end

  it 'counts every row of the pair per status, the board rows through their state' do
    rows = [season_row('len', Date.new(2026, 8, 20), :missing), season_row('x', Date.new(2026, 9, 1), :cancelled)]
    expect(view(rows).status_counts).to eq(pending: 1, missing: 2, upcoming: 1, in: 1, cancelled: 1)
  end

  it 'filters every row by status, and a state chip keeps the board rows only', :aggregate_failures do
    rows = [season_row('len', Date.new(2026, 8, 20), :missing), season_row('src', nil, :pending, kind: :source)]
    pair = view(rows)
    expect(keys(pair.visible(filters(status: 'missing')))).to eq(%w[len b3])
    expect(keys(pair.visible(filters(status: 'pending')))).to eq(%w[b2 src])
    expect(keys(pair.visible(filters(state: 'needs_review')))).to eq(%w[b2])
  end

  it 'ignores a state chip on a pair without the board (its chips are not shown there)' do
    rows = [season_row('a', Date.new(2023, 11, 5), :missing)]
    expect(keys(view(rows, board: nil).visible(filters(state: 'needs_review')))).to eq(%w[a])
  end

  it 'counts the rows hidden as done: the past board rows committed with results, the past rows of the other seasons in' do
    rows = [season_row('old', Date.new(2026, 8, 20), :in), season_row('soon', Date.new(2027, 3, 1), :in)]
    expect(view(rows).done_count).to eq(2)
  end

  it 'hides the past rows already in unless show_done, and the unlinked board rows unless show_unlinked', :aggregate_failures do
    rows = [season_row('old', Date.new(2026, 8, 20), :in), season_row('soon', Date.new(2027, 3, 1), :upcoming)]
    pair = view(rows)
    expect(keys(pair.visible(SeasonBoard::Filters.none))).to eq(%w[b2 b4 soon])
    expect(keys(pair.visible(filters(show_unlinked: false)))).to eq(%w[old b1 b2 b4 soon])
  end
end
