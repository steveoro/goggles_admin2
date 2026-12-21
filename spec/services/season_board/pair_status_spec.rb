# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) The status of a row of a year pair; a row of the board's FIN season gets it from its state.
RSpec.describe SeasonBoard::PairStatus, type: :service do
  let(:today) { Date.new(2026, 12, 21) }

  def status_of(state, first_date = nil) = described_class.for_board_row(Struct.new(:state, :first_date).new(state, first_date), today:)

  it 'lists the statuses in display order' do
    expect(described_class::STATUSES).to eq(%i[pending missing upcoming in cancelled])
  end

  it 'gives the cancelled rows their own status' do
    expect(status_of(:cancelled, today + 30)).to eq(:cancelled)
  end

  it 'counts a row committed with results in' do
    expect(status_of(:committed_with_results, today - 30)).to eq(:in)
  end

  it 'counts every state waiting on the pipeline or a push as pending' do
    states = %i[sql_pending prepare_failed needs_review ready_to_commit in_review results_ready structure_ready manifest_pending]
    expect(states.map { |state| status_of(state, today - 3) }).to all(eq(:pending))
  end

  it 'gives a row in no pending state upcoming when it starts after today, missing otherwise', :aggregate_failures do
    expect(status_of(:link_not_crawled, today + 1)).to eq(:upcoming)
    expect(status_of(:link_not_crawled, today)).to eq(:missing)
    expect(status_of(:not_linked, nil)).to eq(:missing)
    expect(status_of(:structure_committed, today - 10)).to eq(:missing)
  end
end
