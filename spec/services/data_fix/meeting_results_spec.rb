# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::MeetingResults do
  describe '.any?' do
    it 'is true for a meeting with an individual result' do
      result = FactoryBot.create(:meeting_individual_result)
      expect(described_class.any?(result.meeting_program.meeting_event.meeting_session.meeting_id)).to be(true)
    end

    it 'is true for a meeting with only a relay result' do
      result = FactoryBot.create(:meeting_relay_result)
      meeting_id = result.meeting_program.meeting_event.meeting_session.meeting_id
      expect(GogglesDb::MeetingIndividualResult.joins(meeting_program: { meeting_event: :meeting_session })
                                               .exists?(meeting_sessions: { meeting_id: })).to be(false)
      expect(described_class.any?(meeting_id)).to be(true)
    end

    it 'is false for a meeting without results' do
      expect(described_class.any?(FactoryBot.create(:meeting).id)).to be(false)
    end

    it 'is false for nil' do
      expect(described_class.any?(nil)).to be(false)
    end
  end
end
