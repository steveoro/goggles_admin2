# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'data_fix/commit_summary/_overview.html.haml' do
  let(:breakdown) { { reassign: 0, merge: 0, delete: 0, ignored: 0, correction_inactive: 0, delete_inactive: 0 } }
  let(:overwrite_deletions) { 0 }
  # (the relay block rows: none here, see commits_controller_relay_overwrite_spec)
  let(:relay_breakdown) { { moves: 0, correction_inactive: 0, deleted: 0, delete_inactive: 0, merged: 0, kept: 0, review: 0 } }
  let(:team_change_counts) { { team_changes: 0, badge_moves: 0, badge_team_change_creates: 0 } }
  let(:badge_team_changes) { [] }

  # (the stored Phase 5 '_meta' read for the reasons of the corrections in place, 0.10.124)
  let(:phase5_meta) { {} }
  let(:source_choice_text) { nil }

  def render_overview
    planner = instance_double(DataFix::ResultOutcomePlanner, warnings: [])
    commit_summary = instance_double(
      DataFix::CommitSummary,
      meeting: { 'id' => 1, 'name' => 'Overview Spec Meeting', 'header_date' => '2026-11-30', 'matched_by' => 'fin' },
      new_teams: [], new_swimmers: [], result_free?: false, result_outcome_planner: planner, team_scores: [],
      rows: [DataFix::CommitSummary::Row.new(key: :results, existing: 4, new: 1)],
      overwrite_deletions:, overwrite_breakdown: breakdown, relay_overwrite_breakdown: relay_breakdown, relay_move_reasons: {},
      outcome_counts: Hash.new(0).merge(net_mir_delta: -1),
      team_change_counts:, badge_team_changes:, pipeline: instance_double(DataFix::Pipeline, phase_meta: phase5_meta), source_choice_text:
    )
    render(partial: 'data_fix/commit_summary/overview', locals: { commit_summary: })
    Nokogiri::HTML.fragment(rendered)
  end

  def overwrite_rows(page) = page.css('#commit-summary-counts tr[data-overwrite-row]').index_by { |row| row['data-overwrite-row'] }
  def team_change_rows(page) = page.css('#commit-summary-counts tr[data-team-change-row]').index_by { |row| row['data-team-change-row'] }

  describe 'the source rule (0.20.31)' do
    it 'says in one line which source is committed and why' do
      expect(render_overview.at_css('#commit-summary-source-choice')).to be_nil
    end

    context 'with a source the rule covers' do
      let(:source_choice_text) { 'Source: the FICR crawl' }

      it 'shows the line in the meeting card' do
        expect(render_overview.at_css('#commit-summary-source-choice').text).to include('Source: the FICR crawl')
      end
    end
  end

  describe 'team changes (0.10.111)' do
    let(:entry) do
      { 'swimmer_key' => 'A', 'swimmer_name' => 'ROSSI MARIO', 'swimmer_id' => 11, 'badge_id' => 227_077, 'from_team_id' => 1691,
        'from_team_name' => 'Vita ssd', 'to_team_id' => nil, 'to_team_name' => 'Ita 12001 ssd', 'to_team_label' => 'Ita 12001 ssd (nuova squadra)',
        'action' => 'move', 'blockers' => [], 'resolved' => true, 'choice_stale' => false }
    end

    it 'shows neither count rows nor the card without any team change' do
      page = render_overview
      expect(team_change_rows(page)).to be_empty
      expect(page.at_css('#commit-summary-badge-team-changes')).to be_nil
    end

    it 'shows one count row per non-zero team change count' do
      team_change_counts.merge!(team_changes: 6, badge_moves: 5)
      rows = team_change_rows(render_overview)

      expect(rows.keys).to eq(%w[team_changes badge_moves])
      expect(rows['team_changes'].text).to include(I18n.t('data_fix.commit_summary.team_changes'), '6')
      expect(rows['badge_moves'].text).to include(I18n.t('data_fix.commit_summary.badge_moves'), '5')
    end

    it 'lists the badge team changes: swimmer, badge, from → to, moved or new badge, and the unconfirmed defaults' do
      badge_team_changes.push(entry, entry.merge('swimmer_key' => 'B', 'swimmer_name' => 'BIANCHI LUCA', 'badge_id' => 227_023, 'action' => 'create',
                                                 'blockers' => ['used_elsewhere'], 'resolved' => false))
      card = render_overview.at_css('#commit-summary-badge-team-changes')
      items = card.css('li[data-badge-team-change]').index_by { |item| item['data-badge-team-change'] }

      expect(card.text).to include(I18n.t('data_fix.commit_summary.badge_team_changes'))
      expect(items['A'].text.squish).to include('ROSSI MARIO', '#227077', 'Vita ssd → Ita 12001 ssd (nuova squadra)',
                                                I18n.t('data_fix.commit_summary.badge_team_change_move'))
      expect(items['A'].text).not_to include(I18n.t('data_fix.commit_summary.badge_team_change_unconfirmed'))
      expect(items['B'].text.squish).to include('BIANCHI LUCA', '#227023', I18n.t('data_fix.commit_summary.badge_team_change_create'),
                                                I18n.t('data_fix.commit_summary.badge_team_change_unconfirmed'),
                                                I18n.t('data_fix.commit_summary.badge_team_change_blockers.used_elsewhere'))
    end
  end

  it 'shows no reconciliation row when no candidate has an action' do
    expect(overwrite_rows(render_overview)).to be_empty
  end

  it 'shows the in-place corrections even without any purge deletion' do
    breakdown[:reassign] = 2
    rows = overwrite_rows(render_overview)

    expect(rows.keys).to eq(%w[reassign])
    expect(rows['reassign'].text).to include(I18n.t('data_fix.commit_summary.outcome_reassignments'), '2')
  end

  context 'with corrections in place moving results to another program (0.10.124)' do
    let(:phase5_meta) do
      candidate = { 'target_state' => 'target_unbound', 'action' => 'correct', 'meeting_program_key' => '1-100SL-M45-M' }
      { DataFix::OverwriteMetadata::META_KEY => {
        'correction_enabled' => true, 'purge_enabled' => false,
        'snapshot' => { 'version' => DataFix::IndividualResultOverwriteReconciler::SNAPSHOT_VERSION, 'candidates' => [
          candidate.merge('id' => 1, 'merge_target_program_key' => '1-100SL-M50-M'),
          candidate.merge('id' => 2, 'merge_target_program_key' => '2-100SL-M45-F', 'review_reasons' => ['outcome_change']),
          candidate.merge('id' => 3, 'merge_target_program_key' => '1-100SL-M50-M', 'action' => 'keep')
        ] }
      } }
    end

    it 'counts the moved results by reason under the corrections row (the kept ones not counted)' do
      breakdown[:reassign] = 2
      rows = overwrite_rows(render_overview)

      expect(rows.keys).to eq(%w[reassign move_category move_gender move_session move_outcome])
      expect(rows['move_category'].text).to include(I18n.t('data_fix.commit_summary.move_reasons.category'), '1')
      expect(rows['move_gender'].text).to include(I18n.t('data_fix.commit_summary.move_reasons.gender'), '1')
      expect(rows['move_session'].text).to include(I18n.t('data_fix.commit_summary.move_reasons.session'), '1')
      expect(rows['move_outcome'].text).to include(I18n.t('data_fix.commit_summary.move_reasons.outcome'), '1')
    end

    it 'shows no reason row without corrections in place' do
      expect(overwrite_rows(render_overview).keys).to be_empty
    end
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
