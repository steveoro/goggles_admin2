# frozen_string_literal: true

require 'rails_helper'

# Step 5 program cards and the one rank rule (re-import corrections, phase A): rank-0 rows last, the rank note of a
# recomputed or unverified program (Import::Phase5Steps::RankNotes#note_for).
RSpec.describe 'data_fix/_result_program_card.html.haml' do
  let(:program_key) { '1-50SL-M30-M' }

  def staged_row(name, seconds, rank, disqualified: false)
    GogglesDb::DataImportMeetingIndividualResult.new(import_key: "#{program_key}/M|#{name}|Ugo|1990|ZZ Team", meeting_program_key: program_key,
                                                     swimmer_key: "M|#{name}|Ugo|1990|ZZ Team", rank:, minutes: 0, seconds:, hundredths: 0,
                                                     disqualified:)
  end

  def render_card(results, rank_note: nil)
    # (a BaseController helper_method, missing in a view spec)
    without_partial_double_verification { allow(view).to receive(:swimmer_has_missing_data?).and_return({}) }
    render(partial: 'data_fix/result_program_card',
           locals: { program_key:, results:, deletion_candidates: [], swimmers_by_id: {}, swimmers_by_key: {}, teams_by_id: {},
                     teams_by_key: {}, team_key_by_swimmer_key: {}, laps_by_parent_key: {}, card_index: 0, program_card_index_by_key: {},
                     outcome_planner: nil, rank_note: })
    Nokogiri::HTML.fragment(rendered)
  end

  it 'lists the ranked rows first, then the rank-0 rows, then the disqualified ones' do
    results = [staged_row('NOTIME', 0, 0), staged_row('DSQ', 29, 0, disqualified: true), staged_row('SECOND', 31, 2), staged_row('FIRST', 30, 1)]
    names = render_card(results).css('tbody tr[id$="-row"]').map { |row| row.css('td')[2].text.squish }
    expect(names.map { |text| text[/M\|(\w+)\|/, 1] }).to eq(%w[FIRST SECOND NOTIME DSQ])
  end

  it 'shows the printed → computed note of a recomputed program', :aggregate_failures do
    note = { status: 'recomputed', changes: [['FIRST Ugo', 2, 1]], missing: 0 }
    page = render_card([staged_row('FIRST', 30, 1)], rank_note: note)
    expect(page.at_css('[data-rank-note="recomputed"]').text.squish).to include(I18n.t('data_fix.ranks.recomputed'), 'FIRST Ugo: 2 → 1')
    expect(page.at_css('.card-header').text).to include(I18n.t('data_fix.ranks.recomputed'))
  end

  it 'shows the kept note of a FINA/LEN program, with its badge in yellow', :aggregate_failures do
    page = render_card([staged_row('FIRST', 30, 4)], rank_note: { status: 'kept', changes: [], missing: 0 })
    expect(page.at_css('[data-rank-note="kept"]').text.squish).to include(I18n.t('data_fix.ranks.kept'), I18n.t('data_fix.ranks.kept_hint'))
    expect(page.at_css('.card-header .badge.text-bg-warning').text).to eq(I18n.t('data_fix.ranks.kept'))
  end

  it 'warns that the printed ranks were kept for an unverified program' do
    page = render_card([staged_row('FIRST', 30, 2)], rank_note: { status: 'unverified', changes: [], missing: 3 })
    expect(page.at_css('[data-rank-note="unverified"]').text.squish).to include(I18n.t('data_fix.ranks.unverified_hint', count: 3))
  end

  it 'shows no rank note without one' do
    expect(render_card([staged_row('FIRST', 30, 1)]).at_css('[data-rank-note]')).to be_nil
  end
end
