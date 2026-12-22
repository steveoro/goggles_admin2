# frozen_string_literal: true

require 'rails_helper'

# (0.20.48) A row of a season of a year pair other than the board's FIN season.
RSpec.describe SeasonBoard::SeasonRowComponent, type: :component do
  def season_row(**attrs)
    SeasonBoard::SeasonRow.new(season_id: 252, season_type_code: 'MASFIN', kind: :source, key: '252-src-Trofeo', date: nil,
                               name: 'Trofeo', status: :pending, **attrs)
  end

  def render_row(row) = render_inline(described_class.new(row:, csrf_token: 'tok'))

  it 'offers Prepare and Open in Data-Fix for a waiting source', :aggregate_failures do
    path = Rails.root.join('crawler/data/results.new/252/Trofeo.json').to_s
    render_row(season_row(detail: :waiting, source_path: path))
    form = page.find("form[action='#{Rails.application.routes.url_helpers.sources_prepare_path}']")
    expect(form.find_field('path', type: :hidden).value).to eq(path)
    expect(form.find_field('season_id', type: :hidden).value).to eq('252')
    expect(form.find_field('return_to', type: :hidden).value).to eq('season_board')
    expect(form.find_field('authenticity_token', type: :hidden).value).to eq('tok')
    expect(page).to have_link(I18n.t('season_board.season_rows.open'), href: SeasonBoard::ActionPaths.review_step_path(path, 1))
    expect(page).to have_css('tr#season-row-252-src-trofeo[data-status="pending"]')
    expect(page).to have_text(I18n.t('season_board.season_rows.details.waiting'))
  end

  # (0.20.49 final review) a second file of a row names that row, never "tied to no row"
  it 'names the row a second file is tied to', :aggregate_failures do
    render_row(season_row(detail: :waiting, source_path: '/data/results.new/252/b.json', tied_to: 'Trofeo di Natale'))
    expect(page).to have_text(I18n.t('season_board.season_rows.second_source', name: 'Trofeo di Natale'))
    expect(page).to have_no_text(I18n.t('season_board.season_rows.source'))
  end

  # (0.20.53) the catch-up of a year pair: commit oldest first, from the row
  it 'links a source ready to commit to its commit summary', :aggregate_failures do
    path = '/data/results.new/252/Trofeo.json'
    render_row(season_row(detail: :ready_to_commit, source_path: path, review_phase: 5))
    expect(page).to have_link(I18n.t('season_board.actions.commit'), href: Rails.application.routes.url_helpers.data_fix_commit_summary_path(file_path: path))
    expect(page).to have_no_css('form')
  end

  it 'offers no Prepare on a source already in the DB', :aggregate_failures do
    render_row(season_row(detail: :already_imported, source_path: '/data/results.new/252/Trofeo.json', review_phase: 2))
    expect(page).to have_no_css('form')
    expect(page).to have_no_link(I18n.t('season_board.actions.commit'))
    expect(page).to have_text(I18n.t('season_board.season_rows.details.already_imported'))
  end

  it 'opens the step in review without Prepare for a source already prepared', :aggregate_failures do
    path = '/data/results.new/252/Trofeo.json'
    render_row(season_row(detail: :needs_review, source_path: path, review_phase: 3))
    expect(page).to have_no_css('form')
    expect(page).to have_link(I18n.t('season_board.season_rows.open'), href: SeasonBoard::ActionPaths.review_step_path(path, 3))
  end

  it 'shows a season row with no meeting and no action', :aggregate_failures do
    render_row(season_row(kind: :season, key: '253-s', date: Date.new(2026, 8, 3), name: 'LEN 2026', status: :missing,
                          season_type_code: 'MASLEN'))
    expect(page).to have_css('span.badge[data-federation="LEN"]')
    expect(page).to have_text(I18n.t('season_board.season_rows.no_meeting'))
    expect(page).to have_text('03/08')
    expect(page).to have_no_css('form, a.btn')
  end

  it 'shows the local meeting and its result counts', :aggregate_failures do
    render_row(season_row(kind: :calendar, key: '252-c7', date: Date.new(2025, 11, 9), status: :in, calendar_id: 7, meeting_id: 19_876,
                          mir_count: 320, mrr_count: 12))
    expect(page).to have_text('#19876')
    expect(page).to have_text("#{I18n.t('season_board.counts.mir')} 320")
  end
end
