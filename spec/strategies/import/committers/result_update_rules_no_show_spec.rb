# frozen_string_literal: true

require 'rails_helper'

# A re-import over results stored before the no-show rule (Import::ResultOutcome, Import::Committers::ResultUpdateRules):
# a no-show stored as disqualified is unflagged in place, its printed marker written as the note; a stored real
# disqualification stays; the note of a row that is not disqualified follows the source.
RSpec.describe Import::Committers::ResultUpdateRules do
  let(:sql_log) { [] }
  let(:logger) { Import::PhaseCommitLogger.new(log_path: '/tmp/result-update-rules-no-show-spec.log') }
  let(:timeless) { { minutes: 0, seconds: 0, hundredths: 0 } }

  describe 'with Import::Committers::MeetingIndividualResult' do
    let(:stats) { { mirs_created: 0, mirs_updated: 0, errors: [] } }
    let(:existing) do
      FactoryBot.create(:meeting_individual_result, disqualified: true, rank: 0, **timeless, disqualification_code_type: nil,
                                                    disqualification_notes: nil)
    end
    let(:season_id) { existing.meeting_program.meeting.season_id }
    let(:committer) { Import::Committers::MeetingIndividualResult.new(stats:, logger:, sql_log:) }
    let(:populator) do
      Import::Phase5Populator.new(source_path: '/tmp/zz-no-show-reimport-spec-lt4.json', progress: Import::Progress::Null.new,
                                  **(1..4).to_h { |phase| [:"phase#{phase}_path", "/tmp/zz-no-show-reimport-spec-lt4-phase#{phase}.json"] })
    end

    before(:each) { FactoryBot.create(:team_affiliation, team_id: existing.team_id, season_id:) }

    def import_row(**attributes)
      FactoryBot.build(:data_import_meeting_individual_result,
                       meeting_individual_result_id: existing.id, meeting_program_id: existing.meeting_program_id,
                       swimmer_id: existing.swimmer_id, team_id: existing.team_id, badge_id: existing.badge_id, rank: 0, **timeless,
                       **attributes)
    end

    # The staged row Phase 5 builds from the source row +result+, bound to the stored result.
    def staged_from_source(result)
      populator.send(:create_mir_record, import_key: "1-50SL-M45-M/zz-no-show-#{existing.id}", result:, timing: timeless,
                                         swimmer_id: existing.swimmer_id, swimmer_key: 'M|ZZNOSHOW|ADA|1980|ZZ Team', team_id: existing.team_id,
                                         badge_id: existing.badge_id, team_key: 'ZZ Team', meeting_program_id: existing.meeting_program_id,
                                         meeting_program_key: '1-50SL-M45-M', meeting_individual_result_id: existing.id)
    end

    it 'unflags a no-show stored as disqualified, in place, writing its printed marker as the note (staged by Phase 5)', :aggregate_failures do
      expect { committer.commit(staged_from_source({ 'ranking' => 'NP', 'timing' => '' }), season_id:) }
        .not_to change(GogglesDb::MeetingIndividualResult, :count)

      expect(existing.reload).to have_attributes(disqualified: false, rank: 0, minutes: 0, seconds: 0, hundredths: 0,
                                                 disqualification_code_type_id: nil, disqualification_notes: 'NP')
      expect(sql_log.join).to include('`disqualified`=FALSE', "`disqualification_notes`='NP'")
    end

    it 'keeps the note an older import stored on a no-show when the source prints the same marker' do
      existing.update!(disqualification_notes: 'NP')
      committer.commit(import_row(disqualified: false, notes: 'NP'), season_id:)
      expect(existing.reload).to have_attributes(disqualified: false, disqualification_notes: 'NP')
    end

    it 'unflags a timeless row the source prints without any marker, with no note' do
      committer.commit(staged_from_source({ 'ranking' => '', 'timing' => '' }), season_id:)
      expect(existing.reload).to have_attributes(disqualified: false, disqualification_notes: nil)
    end

    it 'keeps a stored real disqualification with its code and reason when the source gives no text', :aggregate_failures do
      code = GogglesDb::DisqualificationCodeType.first
      existing.update!(disqualification_code_type: code, disqualification_notes: 'Falsa partenza')
      committer.commit(staged_from_source({ 'ranking' => 'SQ', 'timing' => 'SQ' }), season_id:)
      expect(existing.reload).to have_attributes(disqualified: true, disqualification_code_type_id: code.id,
                                                 disqualification_notes: 'Falsa partenza')
    end

    it 'keeps a retired swimmer disqualified, writing the marker as the note and the "did not finish" code' do
      committer.commit(staged_from_source({ 'ranking' => 'RT', 'timing' => '' }), season_id:)
      expect(existing.reload).to have_attributes(disqualified: true, disqualification_notes: 'RT',
                                                 disqualification_code_type_id: GogglesDb::DisqualificationCodeType.find_by(code: 'GK').id)
    end

    it 'clears the code of a no-show stored with one, and the note of a row the source makes valid', :aggregate_failures do
      existing.update!(disqualification_code_type: GogglesDb::DisqualificationCodeType.first)
      committer.commit(import_row(disqualified: false, notes: 'Assente'), season_id:)
      expect(existing.reload).to have_attributes(disqualified: false, disqualification_code_type_id: nil, disqualification_notes: 'Assente')

      committer.commit(import_row(disqualified: false, notes: nil, rank: 1, seconds: 31), season_id:)
      expect(existing.reload).to have_attributes(disqualified: false, rank: 1, seconds: 31, disqualification_notes: nil)
    end

    it 'creates a new no-show with its marker as the note' do
      existing # (the program and the team affiliation)
      row = import_row(meeting_individual_result_id: nil, disqualified: false, notes: 'NP', swimmer_id: FactoryBot.create(:swimmer).id)
      expect { committer.commit(row, season_id:) }.to change(GogglesDb::MeetingIndividualResult, :count).by(1)
      expect(GogglesDb::MeetingIndividualResult.last).to have_attributes(disqualified: false, rank: 0, disqualification_notes: 'NP')
    end
  end

  describe 'with Import::Committers::MeetingRelayResult' do
    let(:stats) { { mrrs_created: 0, mrrs_updated: 0, errors: [] } }
    let(:existing) { FactoryBot.create(:meeting_relay_result, disqualified: true, rank: 0, **timeless, disqualification_notes: nil) }
    let(:committer) { Import::Committers::MeetingRelayResult.new(stats:, logger:, sql_log:) }

    def import_row(**attributes)
      FactoryBot.build(:data_import_meeting_relay_result, meeting_relay_result_id: existing.id, meeting_program_id: existing.meeting_program_id,
                                                          team_id: existing.team_id, rank: 0, **timeless, **attributes)
    end

    it 'unflags a relay no-show stored as disqualified, writing its marker as the note', :aggregate_failures do
      committer.commit(import_row(disqualified: false, notes: 'NP'), program_id: existing.meeting_program_id)
      expect(existing.reload).to have_attributes(disqualified: false, rank: 0, disqualification_notes: 'NP')
      expect(sql_log.join).to include('`disqualified`=FALSE', "`disqualification_notes`='NP'")
    end

    it 'keeps a stored relay disqualification and its reason when the source gives no text' do
      existing.update!(disqualification_notes: 'Cambio anticipato')
      committer.commit(import_row(disqualified: true, notes: nil), program_id: existing.meeting_program_id)
      expect(existing.reload).to have_attributes(disqualified: true, disqualification_notes: 'Cambio anticipato')
    end
  end
end
