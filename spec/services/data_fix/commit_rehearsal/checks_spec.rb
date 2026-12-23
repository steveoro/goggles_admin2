# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::CommitRehearsal::Checks do
  let(:season) { closed_health_season }
  let(:meeting) { FactoryBot.create(:meeting, season:) }

  def relay(minutes:, seconds:, hundredths:, note:)
    mrr = health_add_mrr(meeting)
    # rubocop:disable-next Rails/SkipsModelValidations
    mrr.update_columns(minutes:, seconds:, hundredths:, rank: 0, disqualified: false, disqualification_notes: note, meeting_relay_swimmers_count: 0)
    mrr
  end

  # (0.20.54) 4° Trofeo Christmas Swim 2026: the three "NP" relays made the rehearsal shout "relays without swimmers".
  describe '.relays_without_swimmers' do
    it 'leaves out a timeless relay whose note says it did not start, never one with a time or another note', :aggregate_failures do
      relay(minutes: 0, seconds: 0, hundredths: 0, note: 'NP')
      relay(minutes: 0, seconds: 0, hundredths: 0, note: 'Assente')
      timed = relay(minutes: 3, seconds: 18, hundredths: 60, note: 'NP')
      retired = relay(minutes: 0, seconds: 0, hundredths: 0, note: 'RT')
      bare = relay(minutes: 0, seconds: 0, hundredths: 0, note: nil)
      expect(described_class.relays_without_swimmers(meeting.id)).to contain_exactly(timed.id, retired.id, bare.id)
    end

    it 'leaves out a relay with swimmers' do
      mrr = relay(minutes: 2, seconds: 1, hundredths: 53, note: nil)
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr)
      expect(described_class.relays_without_swimmers(meeting.id)).to be_empty
    end
  end

  # (0.20.58) Swim Mi Cup Merry X-Master 2026: the PDF prints 63 relays with a team and a time only.
  describe '.call with the relays the source gives without members' do
    let(:bare) { relay(minutes: 1, seconds: 49, hundredths: 6, note: nil) }
    let(:lost) { relay(minutes: 1, seconds: 52, hundredths: 10, note: nil) }

    def check(checks, key) = checks.find { |row| row['key'] == key }

    it 'lists them apart, as a notice: only a relay that lost its members fails the check', :aggregate_failures do
      ids = [bare.id, lost.id]
      checks = described_class.call(meeting.id, bare_relay_ids: [bare.id])
      expect(ids).to all(be_positive)
      expect(check(checks, 'relays_without_swimmers')).to include('count' => 1, 'ids' => [lost.id])
      expect(check(checks, 'relays_bare_in_source')).to include('count' => 1, 'ids' => [bare.id])
    end

    it 'fails for every relay without swimmers when the source gives the members of all of them', :aggregate_failures do
      ids = [bare.id, lost.id]
      checks = described_class.call(meeting.id)
      expect(check(checks, 'relays_without_swimmers')['ids']).to match_array(ids)
      expect(check(checks, 'relays_bare_in_source')).to include('count' => 0, 'ids' => [])
    end

    it 'leaves out of the notice a relay stored with swimmers by an earlier import' do
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: bare)
      expect(check(described_class.call(meeting.id, bare_relay_ids: [bare.id]), 'relays_bare_in_source')['count']).to eq(0)
    end
  end
end
