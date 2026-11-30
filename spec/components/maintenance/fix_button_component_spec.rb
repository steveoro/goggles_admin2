# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Maintenance::FixButtonComponent, type: :component do
  let(:finding) do
    FactoryBot.create(:ops_health_finding, check_key: 'meetings.no_results.unflagged', payload: { 'cancel' => { 'meeting_id' => 7 } })
  end

  it 'renders one button per operation of the finding, opening the prefilled form' do
    render_inline(described_class.new(finding:))
    expect(page).to have_link(I18n.t('maintenance.operations.meeting_set_cancelled.fix_label'),
                              href: "/operations/meeting.set_cancelled/new?finding_id=#{finding.id}")
  end

  it 'renders compact icon buttons with the label as title' do
    render_inline(described_class.new(finding:, compact: true))
    link = page.find('a[data-operation-key="meeting.set_cancelled"]')
    expect(link[:class]).to include('btn-sm')
    expect(link[:title]).to eq(I18n.t('maintenance.operations.meeting_set_cancelled.fix_label'))
  end

  describe 'on a duplicate-badge finding' do
    let(:badges) do
      [{ 'id' => 11, 'team_id' => 5, 'team_name' => 'COOPERNUOTO', 'category_code' => 'M35' },
       { 'id' => 12, 'team_id' => 6, 'team_name' => 'RARI NANTES', 'category_code' => 'M40' }]
    end

    def dup_finding(payload)
      FactoryBot.create(:ops_health_finding, check_key: 'badges.duplicate.possible', group_key: 'badges', subject_type: 'swimmer', payload:)
    end

    it 'renders one Delete badge button per deletable badge, with its badge_id, between the merge buttons (registry order)' do
      dup = dup_finding('badges' => badges, 'deletable_ids' => [11, 12])
      render_inline(described_class.new(finding: dup))
      expect(page.all('a[data-operation-key]').pluck('data-operation-key')).to eq(%w[badge.merge badge.delete badge.delete team.merge])
      scope = 'maintenance.operations.badge_delete'
      expect(page).to have_link(I18n.t("#{scope}.fix_label_for", id: 11, details: 'COOPERNUOTO, M35'),
                                href: "/operations/badge.delete/new?badge_id=11&finding_id=#{dup.id}")
      expect(page).to have_link(I18n.t("#{scope}.fix_label_for", id: 12, details: 'RARI NANTES, M40'),
                                href: "/operations/badge.delete/new?badge_id=12&finding_id=#{dup.id}")
      expect(page).to have_link(I18n.t('maintenance.operations.badge_merge.fix_label'), href: "/operations/badge.merge/new?finding_id=#{dup.id}")
    end

    it 'keeps the badge labels as titles in compact mode, and renders no Delete badge button without deletable badges' do
      render_inline(described_class.new(finding: dup_finding('badges' => badges, 'deletable_ids' => [12]), compact: true))
      link = page.find('a[data-operation-key="badge.delete"]')
      expect(link[:title]).to eq(I18n.t('maintenance.operations.badge_delete.fix_label_for', id: 12, details: 'RARI NANTES, M40'))

      render_inline(described_class.new(finding: dup_finding('badges' => badges)))
      expect(page.all('a[data-operation-key]').pluck('data-operation-key')).to eq(%w[badge.merge team.merge])
    end
  end

  it 'renders an explicit operation with its params only (commit report, follow-ups)' do
    render_inline(described_class.new(operation_key: 'ranks.recompute', params: { 'meeting_id' => 9, 'other' => 1 }, origin: 'health'))
    expect(page).to have_link(href: '/operations/ranks.recompute/new?meeting_id=9&origin=health')
  end

  it 'renders nothing when no operation applies, for a resolved finding, or when the operations are disabled' do
    expect(render_inline(described_class.new(finding: FactoryBot.create(:ops_health_finding, check_key: 'season.setup'))).to_html).to be_blank
    finding.update!(status: 'resolved')
    expect(render_inline(described_class.new(finding:)).to_html).to be_blank
    finding.update!(status: 'open')
    Ops::Setting.store!(Maintenance::ENABLED_SETTING, false)
    expect(render_inline(described_class.new(finding:)).to_html).to be_blank
  end
end
