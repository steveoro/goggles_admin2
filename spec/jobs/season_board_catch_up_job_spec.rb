# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SeasonBoardCatchUpJob do
  let(:seasons) { [FactoryBot.build_stubbed(:season, id: 232)] }
  let(:item) { SeasonBoard::CatchUp::Item.new(season_id: 232, path: '/d/x.json', base: 'x', date: nil, name: 'x') }
  let(:plan) do
    SeasonBoard::CatchUp::Plan.new(pdfs: [item], prepares: [item, item], next_up: SeasonBoard::CatchUp::Next.new(item:, request: nil), holder: nil,
                                   holder_staged: false, staging_wait: 0, counts: { to_prepare: 2, pdfs: 1 }, skipped: { 'y' => :busy })
  end

  before(:each) do
    allow(SeasonBoard::YearPairs).to receive(:seasons).with(2024).and_return(seasons)
    Ops::Snapshot.where(key: SeasonBoard::CatchUp::State.key(2024)).delete_all
  end

  it 'runs on the default queue' do
    expect(described_class.new(year: 2024).queue_name).to eq('default')
  end

  it 'runs the pass of the pair and stores its outcome' do
    allow(SeasonBoard::CatchUp).to receive(:new).with(seasons:).and_return(instance_double(SeasonBoard::CatchUp, call: plan))
    SeasonBoard::CatchUp::State.queue!(2024)
    expect(SeasonBoard::CatchUp::State.queued?(2024)).to be(true)

    described_class.perform_now(year: 2024)
    expect(SeasonBoard::CatchUp::State.read(2024)).to include('queued_at' => be_present, 'finished_at' => be_present,
                                                              'counts' => { 'to_prepare' => 2, 'pdfs' => 1 },
                                                              'queued' => { 'pdfs' => 1, 'prepares' => 2, 'staged' => 'x' })
    expect(SeasonBoard::CatchUp::State.queued?(2024)).to be(false)
  end

  it 'stores the error and frees the button when the pass fails' do
    allow(SeasonBoard::CatchUp).to receive(:new).and_raise(RuntimeError, 'disk gone')
    SeasonBoard::CatchUp::State.queue!(2024)
    expect { described_class.perform_now(year: 2024) }.not_to raise_error
    expect(SeasonBoard::CatchUp::State.read(2024)).to include('error' => 'RuntimeError: disk gone', 'finished_at' => be_present)
    expect(SeasonBoard::CatchUp::State.queued?(2024)).to be(false)
  end

  it 'reads a queued pass as queued for 30 minutes at most' do
    SeasonBoard::CatchUp::State.queue!(2024, now: 31.minutes.ago)
    expect(SeasonBoard::CatchUp::State.queued?(2024)).to be(false)
  end
end
