# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::CommitSummary do
  let(:pipeline) do
    instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_meta: {}, phase_data: {})
  end
  let(:counts) do
    Hash.new(0).merge(candidate_reassign: 2, candidate_merge: 1, candidate_delete: 3, candidate_ignored: 4,
                      candidate_correction_inactive: 5, candidate_delete_inactive: 6)
  end

  before(:each) do
    planner = instance_double(DataFix::ResultOutcomePlanner, counts:, warnings: [])
    allow(DataFix::ResultOutcomePlanner).to receive(:new).and_return(planner)
    allow(DataFix::BadgeTeamChange).to receive(:for_pipeline).and_return({})
  end

  # (0.20.49) one score per team, as the commit stores them (DataFix::TeamScores)
  it 'counts one team score per team in the summary JSON' do
    phase2 = { 'teams' => [{ 'key' => 'A', 'team_id' => 7 }, { 'key' => 'A bis', 'team_id' => 7 }, { 'key' => 'B', 'team_id' => 8 }],
               'team_scores' => [{ 'team_key' => 'A', 'rank' => 1 }, { 'team_key' => 'B', 'rank' => 2 }, { 'team_key' => 'A bis', 'rank' => 3 }] }
    allow(pipeline).to receive(:phase_data) { |phase| phase == 2 ? phase2 : {} }
    summary = described_class.new(pipeline:, summary: Object.new)
    expect([summary.team_scores_count, summary.team_scores.size]).to eq([2, 3])
  end

  # (0.20.49 final review) the raw Phase 2 entries, as the commit reads them: the aliases are derived (DataFix::TeamAliases),
  # never stored, so a new team printed two ways and an answered alias count one score each
  it 'counts one team score for a new team printed two ways and for an answered alias, from the raw Phase 2 teams', :aggregate_failures do
    cut = { 'phase2' => { 'teams' => [{ 'key' => 'Aquatic Sport Wellnes', 'team_id' => nil }, { 'key' => 'Aquatic Sport Wellne', 'team_id' => nil },
                                      { 'key' => 'Other Club', 'team_id' => 9 }],
                          'team_scores' => [{ 'team_key' => 'Aquatic Sport Wellnes', 'rank' => 1 }, { 'team_key' => 'Other Club', 'rank' => 2 },
                                            { 'team_key' => 'Aquatic Sport Wellne', 'rank' => 3 }] }, 'kept' => 2 }
    answered = { 'phase2' => { 'teams' => [{ 'key' => 'Rari Nantes Roma', 'team_id' => 7 },
                                           { 'key' => 'Rari Nantes Roma Nord', 'team_id' => nil, 'alias_of' => 'Rari Nantes Roma' }],
                               'team_scores' => [{ 'team_key' => 'Rari Nantes Roma Nord', 'rank' => 1 }, { 'team_key' => 'Rari Nantes Roma', 'rank' => 2 }] },
                 'kept' => 1 }
    [cut, answered].each do |example|
      allow(pipeline).to receive(:phase_data) { |phase| phase == 2 ? example['phase2'] : {} }
      expect(described_class.new(pipeline:, summary: Object.new).team_scores_count).to eq(example['kept'])
    end
  end

  # 0.20.31 (DataFix::SourceChoice, recorded by Phase 1)
  describe '#source_choice_text' do
    def text_for(choice, source: '/d/results.new/262/ficr-lt4.json')
      allow(pipeline).to receive(:source_path).and_return(source)
      allow(pipeline).to receive(:phase_meta).with(1).and_return(choice ? { 'source_choice' => choice } : {})
      described_class.new(pipeline:, summary: Object.new).source_choice_text
    end

    let(:crawl_choice) { { 'source' => 'crawl', 'reason' => 'pdf_no_profile', 'pdf' => 'm-res.pdf', 'crawl' => 'ficr-lt4.json', 'provider' => 'ficr' } }

    it 'says which source is committed and whether the source rule chose it' do
      reason = I18n.t('data_fix.source_choice.reasons.pdf_no_profile', pdf: 'm-res.pdf', provider: 'FICR')
      expect(text_for(crawl_choice)).to eq(I18n.t('data_fix.commit_summary.source_choice.crawl_chosen', provider: 'FICR', pdf: 'm-res.pdf', reason:))
      expect(text_for(crawl_choice, source: '/d/results.new/262/m-res-lt4.json'))
        .to eq(I18n.t('data_fix.commit_summary.source_choice.pdf_not_chosen', provider: 'FICR', pdf: 'm-res.pdf', reason:))
    end

    it 'says nothing for a source the rule does not cover' do
      expect(text_for(nil)).to be_nil
    end
  end

  describe 'a malformed overwrite block (the commit preflight blocks it)' do
    let(:pipeline) do
      malformed = { 'individual_result_overwrite' => { 'purge_enabled' => true, 'snapshot' => { 'version' => 9, 'candidates' => [] } } }
      instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_meta: malformed, phase_data: {})
    end

    it 'reads as no overwrite metadata instead of raising' do
      summary = described_class.new(pipeline:, summary: Object.new)
      expect(summary.overwrite_deletions).to eq(0)
      expect(summary.overwrite_breakdown).to include(reassign: 2)
      expect(DataFix::ResultOutcomePlanner).to have_received(:new).with(hash_including(correction_enabled: false, purge_enabled: false,
                                                                                       overwrite_candidates: []))
    end
  end

  describe '#overwrite_breakdown' do
    subject(:breakdown) { described_class.new(pipeline:, summary: Object.new).overwrite_breakdown }

    it 'reports every candidate outcome, including the actions left inactive by a mode switched off' do
      expect(breakdown).to eq(reassign: 2, merge: 1, delete: 3, ignored: 4, correction_inactive: 5, delete_inactive: 6)
    end
  end

  describe 'the relay overwrite block' do
    let(:candidates) do
      [{ 'id' => 1, 'action' => 'correct', 'target_state' => 'target_unbound', 'meeting_program_key' => '1-S4X50SL-160-199-F',
         'merge_target_program_key' => '1-S4X50SL-120-159-F' },
       { 'id' => 2, 'action' => 'delete', 'merge' => true, 'target_state' => 'target_bound' },
       { 'id' => 3, 'action' => 'delete', 'merge' => false, 'target_state' => 'target_bound' },
       { 'id' => 4, 'action' => 'keep', 'target_state' => 'target_conflict', 'review_required' => true }]
    end
    let(:block) do
      { 'correction_enabled' => true, 'purge_enabled' => true,
        'snapshot' => { 'version' => DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION, 'candidates' => candidates } }
    end
    let(:pipeline) do
      instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_data: {},
                                         phase_meta: { 'relay_result_overwrite' => block })
    end
    let(:summary) { described_class.new(pipeline:, summary: Object.new) }

    it 'counts what the commit does with the switches on, and the deletions the acknowledgement covers', :aggregate_failures do
      expect(summary.relay_overwrite_breakdown).to eq(moves: 1, correction_inactive: 0, deleted: 2, delete_inactive: 0, merged: 1, kept: 1, review: 1)
      expect(summary.relay_overwrite_deletions).to eq(2)
      expect(summary.purge_deletions_total).to eq(2)
      expect(summary.relay_move_reasons).to eq('category' => 1)
    end

    it 'reports the actions of a switch that is off as inactive', :aggregate_failures do
      block.merge!('correction_enabled' => false, 'purge_enabled' => false)

      expect(summary.relay_overwrite_breakdown).to include(moves: 0, correction_inactive: 1, deleted: 0, delete_inactive: 2, merged: 0)
      expect(summary.relay_overwrite_deletions).to eq(0)
      expect(summary.relay_move_reasons).to eq({})
    end
  end

  # 0.10.111: the badge team changes of the import (DataFix::BadgeTeamChange) and the results changing team.
  # (0.20.42) a key the commit joins to another one (DataFix::TeamAliases, DataFix::SharedSwimmerIds) is not new
  describe 'the teams and swimmers rows, with keys printed two ways' do
    let(:last_name) { FFaker::NameIT.last_name.upcase.delete("' ") }
    let(:first_name) { "#{FFaker::NameIT.first_name.upcase.delete("' ")} #{FFaker::NameIT.first_name.upcase.delete("' ")} MARIA" }
    let(:phase_data) do
      whole = 'ZZ Gamma Nuoto Master Club'
      swimmer = ->(first, id) { { 'key' => "F|#{last_name}|#{first}|2004|#{whole}", 'swimmer_id' => id, 'complete_name' => "#{last_name} #{first}" } }
      {
        2 => { 'teams' => [{ 'key' => 'Alpha Swim Team', 'team_id' => 7 }, { 'key' => whole, 'team_id' => nil }, { 'key' => whole[0..-2], 'team_id' => nil }] },
        3 => { 'swimmers' => [swimmer.call(first_name, nil), swimmer.call(first_name[0..-2], nil), swimmer.call('BOUND', 42)], 'badges' => [] }
      }
    end
    let(:pipeline) do
      instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_meta: {}, result_free?: false).tap do |double|
        allow(double).to receive(:phase_data) { |phase| phase_data.fetch(phase, {}) }
      end
    end

    it 'counts a cut key as the team or the swimmer of its whole name, not as a new one' do
      rows = described_class.new(pipeline:, summary: Object.new).rows.index_by(&:key)

      expect(rows[:teams]).to have_attributes(existing: 1, new: 1)
      expect(rows[:swimmers]).to have_attributes(existing: 1, new: 1)
    end
  end

  describe 'team changes' do
    let(:new_team_label) { "Ita 12001 ssd (#{I18n.t('data_import.data_fix.new_team_label')})" }
    let(:detections) do
      base = { 'team_key' => 'K', 'from_team_id' => 1691, 'from_team_name' => 'Vita ssd', 'to_team_id' => nil, 'to_team_name' => 'Ita 12001 ssd',
               'choice_stale' => false }
      {
        'A|K' => base.merge('swimmer_key' => 'A', 'swimmer_id' => 11, 'from_badge_id' => 227_077, 'action' => 'move', 'blockers' => [],
                            'resolved' => false),
        'B|K' => base.merge('swimmer_key' => 'B', 'swimmer_id' => 12, 'from_badge_id' => 227_023, 'action' => 'create',
                            'blockers' => ['used_elsewhere'], 'resolved' => true)
      }
    end
    let(:phase_data) do
      {
        2 => { 'teams' => [{ 'key' => 'K', 'team_id' => nil, 'name' => 'Ita 12001 ssd' }] },
        3 => { 'swimmers' => [{ 'key' => 'A', 'complete_name' => 'ROSSI MARIO' }, { 'key' => 'B', 'last_name' => 'BIANCHI', 'first_name' => 'LUCA' }],
               'badges' => [{ 'swimmer_key' => 'A', 'team_key' => 'K', 'badge_id' => nil }, { 'swimmer_key' => 'B', 'team_key' => 'K', 'badge_id' => nil },
                            { 'swimmer_key' => 'C', 'team_key' => 'K', 'badge_id' => 5 }] }
      }
    end
    let(:pipeline) do
      instance_double(DataFix::Pipeline, source_path: '/tmp/commit-summary-spec.json', season: nil, phase_meta: {}, result_free?: false).tap do |double|
        allow(double).to receive(:phase_data) { |phase| phase_data.fetch(phase, {}) }
      end
    end
    let(:commit_summary) { described_class.new(pipeline:, summary: instance_double(DataFix::Pipeline::Summary, stage: 'needs_review', new_teams: [], new_swimmers: [])) }

    before(:each) do
      allow(DataFix::BadgeTeamChange).to receive(:for_pipeline).with(pipeline).and_return(detections)
      counts.merge!(team_changes: 7, badge_moves: 1, badge_team_change_creates: 1)
    end

    it 'gives the planner the detections and the Phase 2 team names, and exposes its team change counts' do
      expect(commit_summary.team_change_counts).to eq(team_changes: 7, badge_moves: 1, badge_team_change_creates: 1)
      expect(DataFix::ResultOutcomePlanner).to have_received(:new).with(hash_including(badge_team_changes: detections,
                                                                                       team_name_by_key: { 'K' => 'Ita 12001 ssd' }))
    end

    it 'lists the badge team changes by swimmer name, with the effective action, the blockers and the confirmation' do
      expect(commit_summary.badge_team_changes).to eq(
        [
          { 'swimmer_key' => 'B', 'swimmer_name' => 'BIANCHI LUCA', 'swimmer_id' => 12, 'badge_id' => 227_023, 'from_team_id' => 1691,
            'from_team_name' => 'Vita ssd', 'to_team_id' => nil, 'to_team_name' => 'Ita 12001 ssd', 'to_team_label' => new_team_label,
            'action' => 'create', 'blockers' => ['used_elsewhere'], 'resolved' => true, 'choice_stale' => false },
          { 'swimmer_key' => 'A', 'swimmer_name' => 'ROSSI MARIO', 'swimmer_id' => 11, 'badge_id' => 227_077, 'from_team_id' => 1691,
            'from_team_name' => 'Vita ssd', 'to_team_id' => nil, 'to_team_name' => 'Ita 12001 ssd', 'to_team_label' => new_team_label,
            'action' => 'move', 'blockers' => [], 'resolved' => false, 'choice_stale' => false }
        ]
      )
    end

    it 'counts a badge moved to the new team as existing, not new (a new badge next to the old one stays new)' do
      expect(commit_summary.rows.find { |row| row.key == :badges }).to have_attributes(existing: 2, new: 1)
    end

    it 'stores the list and its size in the summary JSON (the counts travel with the result outcomes)' do
      json = commit_summary.to_h
      expect(json).to include('badge_team_changes_count' => 2, 'source_choice' => nil)
      expect(json['badge_team_changes'].pluck('badge_id')).to eq([227_023, 227_077])
      expect(json['result_outcomes']).to include(team_changes: 7, badge_moves: 1, badge_team_change_creates: 1)
    end
  end
end
