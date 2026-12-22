# frozen_string_literal: true

require 'rails_helper'

# (0.20.53) The board's "Prepare all" button of a year pair: the catch-up of its seasons other than the board's FIN
# season, plus on the current pair today's planner pass (auto_prepare on).
RSpec.describe SeasonBoard::CatchUpButtonComponent, type: :component do
  around(:each) { |example| I18n.with_locale(:en) { example.run } }

  let(:item) { SeasonBoard::CatchUp::Item.new(season_id: 232, path: '/d/x.json', base: 'x', date: nil, name: 'x') }
  let(:no_counts) { { to_prepare: 0, pdfs: 0, ready_to_commit: 0, needs_review: 0, awaiting_turn: 0, collisions: 0, already_imported: 0 } }

  def plan(counts: {}, **overrides)
    SeasonBoard::CatchUp::Plan.new(pdfs: [], prepares: [], next_up: nil, holder: nil, holder_staged: false, staging_wait: 0, counts: no_counts.merge(counts),
                                   skipped: {}, **overrides)
  end

  def component(**options)
    described_class.new(year: 2024, current_pair: false, plan: plan, pass_queued: false, auto_prepare: true, ops_available: true, **options)
  end

  def button = page.find('#season-board-prepare-all form[action="/season_board/catch_up"] button')

  it 'is enabled with its counts when the plan holds work, posting the year of the pair' do
    render_inline(component(plan: plan(prepares: [item, item], pdfs: [item], counts: { to_prepare: 2, pdfs: 1 })))
    expect(button[:disabled]).to be_nil
    expect(button.text.squish).to eq('Prepare all 2 to prepare · 1 PDF to read')
    expect(page.find('#season-board-prepare-all input[name="year"]', visible: :all).value).to eq('2024')
  end

  it 'is enabled on the current pair while auto_prepare is on (the planner pass), without counts' do
    rendered = component(current_pair: true)
    render_inline(rendered)
    expect(rendered).to have_attributes(enabled?: true, disabled_reason: nil)
    expect(button.text.squish).to eq('Prepare all')
  end

  it 'is disabled with nothing to do' do
    rendered = component(current_pair: true, auto_prepare: false)
    render_inline(rendered)
    expect(rendered).to have_attributes(enabled?: false, disabled_reason: :nothing_to_do)
    expect(button[:disabled]).to be_present
    expect(button[:title]).to eq(I18n.t('season_board.catch_up.disabled.nothing_to_do'))
  end

  it 'is disabled while a pass of the pair is queued' do
    expect(component(plan: plan(prepares: [item]), pass_queued: true).disabled_reason).to eq(:pass_queued)
  end

  it 'is disabled without the ops DB, whatever the plan' do
    expect(component(plan: nil, current_pair: true, ops_available: false).disabled_reason).to eq(:ops_unavailable)
  end

  # (0.20.53 final review M3) the source whose turn it is blocks the staging, not the current season
  it 'is disabled while the staging waits for the source next to commit, naming it', :aggregate_failures do
    holder = item.with(base: '2024-02-10-Regionali_Lombardia', date: Date.new(2024, 2, 10), name: 'Regionali Lombardia')
    rendered = component(plan: plan(holder:, holder_staged: true, staging_wait: 3, counts: { awaiting_turn: 2 }))
    render_inline(rendered)
    expect(rendered.disabled_reason).to eq(:turn_waits)
    expect(button[:title]).to eq(I18n.t('season_board.catch_up.disabled.turn_waits', date: '2024-02-10', name: 'Regionali Lombardia'))
    expect(component(plan: plan(holder:, counts: { awaiting_turn: 2 })).disabled_reason).to eq(:turn_waits)
    expect(component(plan: plan(holder:, staging_wait: 3, counts: { awaiting_turn: 2 })).disabled_reason).to eq(:staging_waits)
  end

  # (0.20.53 final review M2) the switch's turbo stream builds the plan: never the board
  it 'builds the plan of the pair with the stored board counts' do
    allow(SeasonBoard::Snapshot).to receive_messages(read: nil, fetch: nil)
    allow(SeasonBoard::CatchUp).to receive(:new).and_call_original
    described_class.for_pair(year: 2024, board_season: nil)
    expect(SeasonBoard::CatchUp).to have_received(:new).with(hash_including(board_counts: {}))
    expect(SeasonBoard::Snapshot).not_to have_received(:fetch)
  end

  it 'is disabled when the only work left is the staging, waiting for the current season' do
    rendered = component(plan: plan(staging_wait: 3, counts: { awaiting_turn: 2 }))
    render_inline(rendered)
    expect(rendered.disabled_reason).to eq(:staging_waits)
    expect(button[:title]).to eq(I18n.t('season_board.catch_up.disabled.staging_waits', count: 3))
  end
end
