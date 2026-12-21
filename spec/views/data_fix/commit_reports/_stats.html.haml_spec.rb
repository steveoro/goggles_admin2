# frozen_string_literal: true

require 'rails_helper'

# (phase 09: ported from the former data_fix/commit_phase6_report.html.haml spec; the statistics table now lives in
# the persistent commit report, data_fix/commit_reports/_stats)
RSpec.describe 'data_fix/commit_reports/_stats.html.haml' do
  let(:base_stats) do
    {
      meetings_created: 1, team_scores_created: 4, team_scores_updated: 1, team_scores_skipped: 0,
      team_links_auto_fixed: 0, affiliation_links_auto_fixed: 0, errors: []
    }
  end

  def render_report(stats)
    render(partial: 'data_fix/commit_reports/stats', locals: { stats: })
  end

  it 'lists the committed team scores in the statistics table' do
    render_report(base_stats)

    expect(rendered).to match(%r{<td>Team Scores</td>\s*<td class=['"]text-center['"]>4</td>\s*<td class=['"]text-center['"]>1</td>})
    expect(rendered).not_to include(I18n.t('data_import.data_fix.team_scores.skipped'))
  end

  it 'shows the team changes card only when a badge or a result changed team', :aggregate_failures do
    render_report(base_stats.merge(badges_team_moved: 0, badge_team_change_creates: 0, mirs_team_changed: 0, mirs_team_swept: 0,
                                   laps_team_realigned: 0))
    expect(rendered).not_to include('Team changes')

    render_report(base_stats.merge(badges_team_moved: 2, badge_team_change_creates: 1, mirs_team_changed: 3, mirs_team_swept: 1,
                                   laps_team_realigned: 5))
    expect(rendered).to include('Team changes')
    expect(rendered).to match(%r{<strong>2</strong>\s*Badges moved to the new team})
    expect(rendered).to match(%r{<strong>1</strong>\s*New badges created next to an old one on another team})
    expect(rendered).to match(%r{<strong>3</strong>\s*Imported results moved to another team})
    expect(rendered).to match(%r{<strong>1</strong>\s*Results moved with their badge \(absent from the source\)})
    expect(rendered).to match(%r{<strong>5</strong>\s*Laps realigned to the new team})
  end

  it 'shows the clean-up card of a re-import only with swept laps, skipped empty laps or deleted programs (0.10.124)', :aggregate_failures do
    render_report(base_stats.merge(laps_swept: 0, laps_empty_skipped: 0, programs_deleted: 0))
    expect(rendered).not_to include('commit-report-cleanup')

    render_report(base_stats.merge(laps_swept: 4, laps_empty_skipped: 0, programs_deleted: 2))
    card = Nokogiri::HTML.fragment(rendered).at_css('#commit-report-cleanup')
    items = card.css('li[data-cleanup-stat]').index_by { |item| item['data-cleanup-stat'] }
    expect(card.text).to include(I18n.t('data_fix.commit_report.cleanup'))
    expect(items.keys).to eq(%w[laps_swept programs_deleted])
    expect(items['laps_swept'].text.squish).to eq("4 #{I18n.t('data_fix.commit_report.cleanup_stats.laps_swept')}")
    expect(items['programs_deleted'].text.squish).to eq("2 #{I18n.t('data_fix.commit_report.cleanup_stats.programs_deleted')}")
  end

  it 'reports the skipped team scores in the auto-fix summary' do
    render_report(base_stats.merge(team_scores_skipped: 2))

    expect(rendered).to include(I18n.t('data_import.data_fix.team_scores.skipped'))
    expect(rendered).to match(%r{<strong>2</strong>\s*#{Regexp.escape(I18n.t('data_import.data_fix.team_scores.skipped'))}})
    # (0.20.44 review) the count also holds the second score of a team ranked twice (Committers::Main#commit_team_scores)
    expect(%i[en it].map { |locale| I18n.t('data_import.data_fix.team_scores.skipped', locale:) })
      .to match([include('unresolved team', 'ranked twice'), include('squadra non risolta', 'classificata due volte')])
  end

  it 'shows the stored-relay card of a re-import only with relay reconciliation stats, the non-zero ones', :aggregate_failures do
    render_report(base_stats.merge(mrrs_reassigned: 0, mrrs_deleted: 0, relay_laps_realigned: 0))
    expect(rendered).not_to include('commit-report-relay-stats')

    render_report(base_stats.merge(mrrs_reassigned: 14, mrrs_deleted: 2, mrrs_merged: 1, mrss_deleted: 8, relay_laps_merged: 0, relay_laps_realigned: 3))
    card = Nokogiri::HTML.fragment(rendered).at_css('#commit-report-relay-stats')
    items = card.css('li[data-relay-stat]').to_h { |item| [item['data-relay-stat'], item.text.squish] }
    expect(card.text).to include(I18n.t('data_import.data_fix.relay_stats.title'))
    expect(items.keys).to eq(%w[mrrs_reassigned mrrs_merged mrrs_deleted mrss_deleted relay_laps_realigned])
    expect(items['mrrs_reassigned']).to eq("14 #{I18n.t('data_import.data_fix.relay_stats.mrrs_reassigned')}")
  end
end
