# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::Phase3Harmonizer do
  describe '.annotate_badge_team_changes!' do
    let(:pending) { { 'swimmer_key' => 'M|ROSSI|Mario|1980|Team A', 'team_key' => 'Team A', 'action' => 'move', 'resolved' => false } }
    let(:resolved) { { 'swimmer_key' => '|BIANCHI|Anna|1990|Team B', 'team_key' => 'Team B', 'action' => 'create', 'resolved' => true } }
    let(:swimmers) do
      [{ 'key' => 'M|ROSSI|Mario|1980|Team A' }, { 'key' => 'F|BIANCHI|Anna|1990|Team B' },
       { 'key' => 'M|VERDI|Luca|1985|Team C', 'badge_team_change' => { 'resolved' => false } }]
    end

    it 'annotates the swimmers of the detections (exact or partial key), clears the stale annotations and counts them' do
      detections = { "#{pending['swimmer_key']}|Team A" => pending, "#{resolved['swimmer_key']}|Team B" => resolved }
      summary = described_class.annotate_badge_team_changes!(swimmers, detections)

      expect(summary).to eq(pending: 1, moves: 1, creates: 1)
      expect(swimmers[0]['badge_team_change']).to eq(pending)
      expect(swimmers[1]['badge_team_change']).to eq(resolved)
      expect(swimmers[2]).not_to have_key('badge_team_change')
    end

    it 'prefers a pending detection when a swimmer has several' do
      other = pending.merge('team_key' => 'Team Z', 'resolved' => true)
      described_class.annotate_badge_team_changes!(swimmers, [other, pending])
      expect(swimmers[0]['badge_team_change']).to eq(pending)
      expect(described_class.annotate_badge_team_changes!(swimmers, {})).to eq(pending: 0, moves: 0, creates: 0)
      expect(swimmers.none? { |swimmer| swimmer.key?('badge_team_change') }).to be true
    end
  end
end
