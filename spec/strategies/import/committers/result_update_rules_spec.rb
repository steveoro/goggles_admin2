# frozen_string_literal: true

require 'rails_helper'

# The update rules of an existing result by the MIR and MRR committers (Import::Committers::ResultUpdateRules):
# what a re-import may clear, and what it never zeroes.
RSpec.describe Import::Committers::ResultUpdateRules do
  let(:sql_log) { [] }
  let(:logger) { Import::PhaseCommitLogger.new(log_path: '/tmp/result-update-rules-spec.log') }

  describe 'with Import::Committers::MeetingIndividualResult' do
    let(:stats) { { mirs_created: 0, mirs_updated: 0, errors: [] } }
    let(:existing) { FactoryBot.create(:meeting_individual_result, disqualification_code_type: nil) }
    let(:season_id) { existing.meeting_program.meeting.season_id }

    before(:each) { FactoryBot.create(:team_affiliation, team_id: existing.team_id, season_id:) }

    def committer(pdf_source: false)
      Import::Committers::MeetingIndividualResult.new(stats:, logger:, sql_log:, pdf_source:)
    end

    def import_row(**attributes)
      FactoryBot.build(:data_import_meeting_individual_result,
                       meeting_individual_result_id: existing.id, meeting_program_id: existing.meeting_program_id,
                       swimmer_id: existing.swimmer_id, team_id: existing.team_id, badge_id: existing.badge_id, rank: existing.rank,
                       minutes: existing.minutes, seconds: existing.seconds, hundredths: existing.hundredths, **attributes)
    end

    it "clears a stored 'out of race' flag for a PDF-extracted source only", :aggregate_failures do
      existing.update!(out_of_race: true)
      committer.commit(import_row(out_of_race: false), season_id:)
      expect(existing.reload.out_of_race).to be(true)

      committer(pdf_source: true).commit(import_row(out_of_race: false), season_id:)
      expect(existing.reload.out_of_race).to be(false)
    end

    it 'sets the flag from any source' do
      committer.commit(import_row(out_of_race: true), season_id:)
      expect(existing.reload.out_of_race).to be(true)
    end

    it 'writes a positive reaction time and never a zero one', :aggregate_failures do
      existing.update!(reaction_time: 0.71)
      committer.commit(import_row(reaction_time: 0), season_id:)
      expect(existing.reload.reaction_time).to eq(BigDecimal('0.71'))

      committer.commit(import_row(reaction_time: 0.68), season_id:)
      expect(existing.reload.reaction_time).to eq(BigDecimal('0.68'))
    end

    it 'writes the staged DSQ code of a disqualified row and clears it once the row is valid again', :aggregate_failures do
      code = GogglesDb::DisqualificationCodeType.first
      committer.commit(import_row(disqualified: true, disqualification_code_type_id: code.id, notes: 'Falsa partenza'), season_id:)
      expect(existing.reload).to have_attributes(disqualified: true, disqualification_code_type_id: code.id,
                                                 disqualification_notes: 'Falsa partenza')

      committer.commit(import_row(disqualified: false), season_id:)
      expect(existing.reload).to have_attributes(disqualified: false, disqualification_code_type_id: nil, disqualification_notes: nil)
    end
  end

  describe 'with Import::Committers::MeetingRelayResult' do
    let(:stats) { { mrrs_created: 0, mrrs_updated: 0, errors: [] } }
    let(:existing) { FactoryBot.create(:meeting_relay_result, disqualification_notes: nil, standard_points: 812.5, meeting_points: 14) }

    def committer(pdf_source: false)
      Import::Committers::MeetingRelayResult.new(stats:, logger:, sql_log:, pdf_source:)
    end

    def import_row(**attributes)
      FactoryBot.build(:data_import_meeting_relay_result,
                       meeting_relay_result_id: existing.id, meeting_program_id: existing.meeting_program_id, team_id: existing.team_id,
                       rank: existing.rank, minutes: existing.minutes, seconds: existing.seconds, hundredths: existing.hundredths,
                       **attributes)
    end

    it 'never zeroes the stored relay points', :aggregate_failures do
      committer.commit(import_row(standard_points: 0, meeting_points: 0), program_id: existing.meeting_program_id)

      expect(existing.reload).to have_attributes(standard_points: BigDecimal('812.5'), meeting_points: BigDecimal('14'))
      expect(sql_log.join).not_to include('_points`')
    end

    it 'writes positive relay points' do
      committer.commit(import_row(standard_points: 820.25), program_id: existing.meeting_program_id)

      expect(existing.reload.standard_points).to eq(BigDecimal('820.25'))
    end

    it "clears a stored 'out of race' flag for a PDF-extracted source only", :aggregate_failures do
      existing.update!(out_of_race: true)
      committer.commit(import_row(out_of_race: false), program_id: existing.meeting_program_id)
      expect(existing.reload.out_of_race).to be(true)

      committer(pdf_source: true).commit(import_row(out_of_race: false), program_id: existing.meeting_program_id)
      expect(existing.reload.out_of_race).to be(false)
    end
  end
end
