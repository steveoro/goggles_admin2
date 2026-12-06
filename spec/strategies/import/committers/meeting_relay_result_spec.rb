# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::MeetingRelayResult do
  let(:stats) { { mrrs_created: 0, mrrs_updated: 0, errors: [] } }
  let(:logger) { Import::PhaseCommitLogger.new(log_path: '/tmp/meeting-relay-result-committer-spec.log') }
  let(:sql_log) { [] }
  let(:committer) { described_class.new(stats: stats, logger: logger, sql_log: sql_log) }
  let(:existing_mrr) { FactoryBot.create(:meeting_relay_result, disqualification_notes: nil) }

  def import_row(**attributes)
    FactoryBot.build(
      :data_import_meeting_relay_result,
      meeting_relay_result_id: existing_mrr.id, meeting_program_id: existing_mrr.meeting_program_id, team_id: existing_mrr.team_id,
      rank: existing_mrr.rank, minutes: existing_mrr.minutes, seconds: existing_mrr.seconds, hundredths: existing_mrr.hundredths,
      **attributes
    )
  end

  describe '#commit' do
    it 'copies the staged DSQ label (notes) to disqualification_notes' do
      committer.commit(import_row(disqualified: true, notes: '  Cambio  irregolare '), program_id: existing_mrr.meeting_program_id)

      expect(existing_mrr.reload).to have_attributes(disqualified: true, disqualification_notes: 'Cambio irregolare')
      expect(sql_log.join).to include("`disqualification_notes`='Cambio irregolare'")
    end

    it 'leaves disqualification_notes alone when a disqualified row has no staged label' do
      existing_mrr.update!(disqualified: true, disqualification_notes: 'kept')
      committer.commit(import_row(disqualified: true, notes: nil), program_id: existing_mrr.meeting_program_id)

      expect(existing_mrr.reload.disqualification_notes).to eq('kept')
      expect(sql_log.join).not_to include('disqualification_notes')
    end

    it 'clears the DSQ flag and notes when the staged row is no longer disqualified' do
      existing_mrr.update!(disqualified: true, disqualification_notes: 'stale')
      committer.commit(import_row(disqualified: false, notes: nil), program_id: existing_mrr.meeting_program_id)

      expect(existing_mrr.reload).to have_attributes(disqualified: false, disqualification_notes: nil)
      expect(sql_log.join).to include('`disqualified`=FALSE', '`disqualification_notes`=NULL')
    end
  end
end
