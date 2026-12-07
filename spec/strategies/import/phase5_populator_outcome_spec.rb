# frozen_string_literal: true

require 'rails_helper'

# The outcome a row is staged with (Import::ResultOutcome, through Import::Phase5Populator#create_mir_record and
# Import::Phase5Steps::RelayStager#create_mrr_record): disqualified only when the source states it; a no-show is staged
# with no time, rank 0, not disqualified, its printed marker in 'notes'. Individual and relay rows follow one rule.
# (The staging rows live in the example transaction; no file is read.)
RSpec.describe Import::Phase5Populator, type: :strategy do
  subject(:populator) do
    described_class.new(source_path: '/tmp/zz-phase5-outcome-spec-lt4.json', progress: Import::Progress::Null.new,
                        **(1..4).to_h { |phase| [:"phase#{phase}_path", "/tmp/zz-phase5-outcome-spec-lt4-phase#{phase}.json"] })
  end

  let(:timed) { { minutes: 0, seconds: 30, hundredths: 0 } }
  let(:timeless) { { minutes: 0, seconds: 0, hundredths: 0 } }

  def stage_mir(result, timing: timeless)
    populator.send(:create_mir_record, import_key: "1-50SL-M45-M/zz-outcome-#{result.to_a.flatten.join('-')}-#{timing[:seconds]}", result:,
                                       timing:, swimmer_id: nil, swimmer_key: 'M|ZZOUTCOME|ADA|1980|ZZ Team', team_id: nil, badge_id: nil,
                                       team_key: 'ZZ Team', meeting_program_id: nil, meeting_program_key: '1-50SL-M45-M',
                                       meeting_individual_result_id: nil)
  end

  def stage_mrr(result, timing: timeless)
    populator.send(:create_mrr_record, import_key: "1-S4X50SL-M120-X/zz-outcome-#{result.to_a.flatten.join('-')}-#{timing[:seconds]}",
                                       result:, timing_hash: timing, team_id: nil, team_affiliation_id: nil, team_key: 'ZZ Team',
                                       meeting_program_id: nil, meeting_program_key: '1-S4X50SL-M120-X', meeting_relay_result_id: nil)
  end

  def outcome_of(row) = [row.disqualified, row.rank, row.notes, row.out_of_race]

  describe 'an individual result' do
    it 'stages a no-show not disqualified, rank 0, its marker as the note (FIN rank, Microplus, PDF status)', :aggregate_failures do
      expect(outcome_of(stage_mir({ 'ranking' => 'NP', 'timing' => '' }))).to eq([false, 0, 'NP', false])
      expect(outcome_of(stage_mir({ 'ranking' => 'NP', 'timing' => 'NP', 'heat_position' => 'NP' }))).to eq([false, 0, 'NP', false])
      expect(outcome_of(stage_mir({ 'status' => 'Assente', 'disqualified' => false }))).to eq([false, 0, 'Assente', false])
    end

    it 'stages a not-classified row the same way', :aggregate_failures do
      expect(outcome_of(stage_mir({ 'status' => 'NC', 'disqualified' => false }))).to eq([false, 0, 'NC', false])
    end

    it 'stages a retired swimmer as disqualified, its marker as the note, with the "did not finish" code', :aggregate_failures do
      row = stage_mir({ 'ranking' => 'RT', 'timing' => '' })
      expect(outcome_of(row)).to eq([true, 0, 'RT', false])
      expect(row.disqualification_code_type_id).to eq(GogglesDb::DisqualificationCodeType.find_by(code: 'GK').id.to_s)
    end

    it 'stages a stated disqualification as before: flag, code and printed reason', :aggregate_failures do
      row = stage_mir({ 'disqualified' => true, 'disqualification_notes' => 'Falsa partenza', 'disqualification_code' => 'GA' }, timing: timed)
      expect(outcome_of(row)).to eq([true, 0, 'Falsa partenza', false])
      expect(row.disqualification_code_type_id).to eq('GA')
      expect(outcome_of(stage_mir({ 'ranking' => 'SQ', 'timing' => 'SQ' }))).to eq([true, 0, nil, false])
    end

    it 'stages a timeless row without any marker not disqualified and without a note' do
      expect(outcome_of(stage_mir({ 'ranking' => '', 'timing' => '' }))).to eq([false, 0, nil, false])
    end

    it 'keeps flagging a non-numeric rank no table knows' do
      expect(outcome_of(stage_mir({ 'ranking' => '*' }))).to eq([true, 0, nil, false])
    end

    it 'stages a no-show marker on a timed row as out of race (rank 0, not disqualified)' do
      expect(outcome_of(stage_mir({ 'ranking' => 'NP', 'timing' => '30.00' }, timing: timed))).to eq([false, 0, 'NP', true])
    end

    it 'stages a valid row with its printed rank and no note' do
      expect(outcome_of(stage_mir({ 'ranking' => '2', 'timing' => '30.00' }, timing: timed))).to eq([false, 2, nil, false])
    end
  end

  describe 'a relay result' do
    it 'follows the same rule', :aggregate_failures do
      expect(outcome_of(stage_mrr({ 'ranking' => 'NP', 'timing' => 'NP' }))).to eq([false, 0, 'NP', false])
      expect(outcome_of(stage_mrr({ 'relay' => true, 'status' => 'Assente', 'disqualified' => false }))).to eq([false, 0, 'Assente', false])
      retired = stage_mrr({ 'ranking' => 'RIT', 'timing' => 'RIT' })
      expect(outcome_of(retired)).to eq([true, 0, 'RIT', false])
      expect(retired.disqualification_code_type_id).to be_nil
      expect(outcome_of(stage_mrr({ 'relay' => true, 'disqualified' => true, 'disqualification_notes' => '1° Cambio anticipato' }))).to eq(
        [true, 0, '1° Cambio anticipato', false]
      )
      expect(outcome_of(stage_mrr({ 'ranking' => nil, 'timing' => nil, 'disqualified' => false }))).to eq([false, 0, nil, false])
      expect(outcome_of(stage_mrr({ 'ranking' => '1', 'timing' => "2'00.00" }, timing: timed))).to eq([false, 1, nil, false])
    end

    it 'stages the disqualification code of a disqualified relay only' do
      row = stage_mrr({ 'relay' => true, 'disqualified' => true, 'disqualification_code' => 'RC' })
      expect(row.disqualification_code_type_id).to eq('RC')
    end
  end
end
