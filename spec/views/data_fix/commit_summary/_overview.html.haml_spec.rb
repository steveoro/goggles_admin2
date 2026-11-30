# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'data_fix/commit_summary/_overview.html.haml' do
  let(:breakdown) { { reassign: 0, merge: 0, delete: 0, ignored: 0, correction_inactive: 0, delete_inactive: 0 } }
  let(:overwrite_deletions) { 0 }

  def render_overview
    planner = instance_double(DataFix::ResultOutcomePlanner, warnings: [])
    commit_summary = instance_double(
      DataFix::CommitSummary,
      meeting: { 'id' => 1, 'name' => 'Overview Spec Meeting', 'header_date' => '2026-11-30', 'matched_by' => 'fin' },
      new_teams: [], new_swimmers: [], result_free?: false, result_outcome_planner: planner, team_scores: [],
      rows: [DataFix::CommitSummary::Row.new(key: :results, existing: 4, new: 1)],
      overwrite_deletions:, overwrite_breakdown: breakdown, outcome_counts: Hash.new(0).merge(net_mir_delta: -1)
    )
    render(partial: 'data_fix/commit_summary/overview', locals: { commit_summary: })
    Nokogiri::HTML.fragment(rendered)
  end

  def overwrite_rows(page) = page.css('#commit-summary-counts tr[data-overwrite-row]').index_by { |row| row['data-overwrite-row'] }

  it 'shows no reconciliation row when no candidate has an action' do
    expect(overwrite_rows(render_overview)).to be_empty
  end

  it 'shows the in-place corrections even without any purge deletion' do
    breakdown[:reassign] = 2
    rows = overwrite_rows(render_overview)

    expect(rows.keys).to eq(%w[reassign])
    expect(rows['reassign'].text).to include(I18n.t('data_fix.commit_summary.outcome_reassignments'), '2')
  end

  it 'lists the correct and delete actions left inactive by a mode switched off' do
    breakdown.merge!(correction_inactive: 3, delete_inactive: 2)
    rows = overwrite_rows(render_overview)

    expect(rows.keys).to eq(%w[correction_inactive delete_inactive])
    expect(rows['correction_inactive'].text).to include(I18n.t('data_fix.commit_summary.outcome_correction_inactive'), '3',
                                                        I18n.t('data_fix.commit_summary.correction_off'))
    expect(rows['delete_inactive'].text).to include(I18n.t('data_fix.commit_summary.outcome_delete_inactive'), '2',
                                                    I18n.t('data_fix.commit_summary.purge_off'))
  end

  context 'with purge deletions (purge on: overwrite_deletions counts the deletes and the merges)' do
    let(:overwrite_deletions) { 3 }

    it 'shows them with the net MIR change' do
      breakdown.merge!(delete: 2, merge: 1)
      rows = overwrite_rows(render_overview)

      expect(rows.keys).to eq(%w[deletions plain_deletions])
      expect(rows['plain_deletions'].text).to include('3', I18n.t('data_fix.commit_summary.net_mir_delta', count: -1))
    end
  end
end
