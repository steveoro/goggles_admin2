# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Maintenance::Operations::ResultsNoShowUnflag do
  let(:meeting) { FactoryBot.create(:meeting) }
  let(:program) { health_individual_program(meeting) }
  let(:relay_program) do
    event = FactoryBot.create(:meeting_event_relay, meeting_session: health_session(meeting))
    FactoryBot.create(:meeting_program_relay, meeting_event: event)
  end
  let(:dsq_code) { GogglesDb::DisqualificationCodeType.first }

  # A MIR of +program+ flagged disqualified without a time (attributes override), last updated two days ago.
  def flagged_mir(note, program: self.program, **attributes)
    row = FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 0, hundredths: 0, rank: 5,
                                                        disqualified: true, disqualification_code_type: nil, disqualification_notes: note,
                                                        **attributes)
    row.update_columns(updated_at: 2.days.ago) # rubocop:disable Rails/SkipsModelValidations
    row
  end

  def flagged_mrr(note, **attributes)
    row = FactoryBot.create(:meeting_relay_result, meeting_program: relay_program, minutes: 0, seconds: 0, hundredths: 0, rank: 3,
                                                   disqualified: true, disqualification_code_type: nil, disqualification_notes: note,
                                                   **attributes)
    row.update_columns(updated_at: 2.days.ago) # rubocop:disable Rails/SkipsModelValidations
    row
  end

  # Runs the UPDATE statements of +plan+ (never its transaction control: the example runs inside a test transaction);
  # returns the number of rows they changed.
  def run_updates(plan)
    connection = ActiveRecord::Base.connection
    update_lines(plan).sum { |statement| connection.exec_update(statement) }
  end

  def update_lines(plan) = plan.significant_lines.grep(/\AUPDATE /)

  # The ids named by the UPDATEs of +plan+.
  def updated_ids(plan) = update_lines(plan).flat_map { |line| line[/`id` IN \(([^)]*)\)/, 1].split(', ').map(&:to_i) }

  describe '#plan' do
    context 'with flagged timeless results of every kind' do
      let!(:no_show) { flagged_mir('NP') }
      let!(:cut_short) { flagged_mir('Non part', rank: 0) }
      let!(:relay) { flagged_mrr('Assente') }
      let!(:kept) do
        { no_note: flagged_mir(nil), blank_note: flagged_mir('  '), retired: flagged_mir('Ritirato'),
          false_start: flagged_mir('Falsa partenza', disqualification_code_type: dsq_code),
          with_time: flagged_mir('NP', seconds: 31, hundredths: 20), with_code: flagged_mir('NP', disqualification_code_type: dsq_code) }
      end
      let(:operation) { described_class.new(season_id: meeting.season_id) }

      it 'counts the no-shows to unflag per note and meeting, without writing' do
        plan = nil
        expect(primary_db_statements { plan = operation.plan }.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
        expect(plan).not_to be_blocked
        expect(plan).to have_attributes(season_id: meeting.season_id, health_group: 'results', subjects: [{ 'type' => 'season', 'id' => meeting.season_id }])
        expect(plan.summary).to include('individual_no_shows' => 2, 'relay_no_shows' => 1, 'ranks_reset' => 2, 'meetings' => 1,
                                        'by_note' => { 'Assente' => { 'individual' => 0, 'relay' => 1 }, 'NP' => { 'individual' => 1, 'relay' => 0 },
                                                       'Non part' => { 'individual' => 1, 'relay' => 0 } },
                                        'by_meeting' => [{ 'meeting_id' => meeting.id, 'meeting' => meeting.description.squish,
                                                           'individual' => 2, 'relay' => 1 }])
        expect(operation.captured_output).to include("- Meeting #{meeting.id}", '2 individual, 1 relay', 'Left flagged (has_code): 1 individual')
      end

      it 'lists what stays flagged per reason, and warns about the no-show notes with a disqualification code' do
        plan = operation.plan
        expect(plan.summary['left_flagged']).to eq(
          'has_code' => { 'individual' => 1, 'relay' => 0, 'by_note' => { 'NP' => { 'individual' => 1, 'relay' => 0 } } },
          'retired' => { 'individual' => 1, 'relay' => 0, 'by_note' => { 'Ritirato' => { 'individual' => 1, 'relay' => 0 } } },
          'other_notes' => { 'individual' => 1, 'relay' => 0, 'by_note' => { 'Falsa partenza' => { 'individual' => 1, 'relay' => 0 } } },
          'no_note' => { 'individual' => 2, 'relay' => 0 }
        )
        expect(plan.warnings).to eq([I18n.t('maintenance.operations.results_no_show_unflag.warnings.has_code', count: 1)])
        expect(updated_ids(plan) & kept.values.map(&:id)).to be_empty
      end

      it 'writes one guarded UPDATE per table and note, in one transaction' do
        plan = operation.plan
        expect(plan.write_statements_count).to eq(3)
        expect(updated_ids(plan)).to contain_exactly(no_show.id, cut_short.id, relay.id)
        expect(update_lines(plan)).to all(include('SET `disqualified` = 0, `rank` = 0, `updated_at` = NOW()', '`disqualified` = 1',
                                                  'COALESCE(`minutes`, 0) = 0', '`disqualification_code_type_id` IS NULL', '`disqualification_notes` = '))
        expect(plan.sql_lines.first).to start_with("-- Data health, unflag no-shows: season_id=#{meeting.season_id}, meeting_id=-")
        expect(plan.sql_lines).to include('START TRANSACTION;', 'COMMIT;')
        expect(Maintenance::ScriptBlocks.split(plan.sql_lines).size).to eq(1)
      end

      it 'unflags exactly the no-shows without a code when its UPDATEs run: rank 0, note kept, updated_at refreshed' do
        plan = operation.plan
        untouched = kept.values.index_with { |row| row.reload.attributes }
        expect(run_updates(plan)).to eq(3)
        [no_show, cut_short, relay].each(&:reload)
        expect([no_show, cut_short, relay]).to all(have_attributes(disqualified: false, rank: 0, disqualification_code_type_id: nil,
                                                                   minutes: 0, seconds: 0, hundredths: 0))
        expect([no_show, cut_short, relay].map(&:disqualification_notes)).to eq(['NP', 'Non part', 'Assente'])
        expect([no_show, cut_short, relay].map(&:updated_at)).to all(be > 1.day.ago)
        expect(untouched.to_h { |row, _before| [row, row.reload.attributes] }).to eq(untouched)
      end
    end

    it 'writes an idempotent script: replayed it changes nothing, and the next dry run has nothing to do' do
      flagged_mir('ASS')
      flagged_mrr('Non partiti')
      plan = described_class.new(season_id: meeting.season_id).plan
      expect(run_updates(plan)).to eq(2)
      expect(run_updates(plan)).to eq(0)
      replan = described_class.new(season_id: meeting.season_id).plan
      expect(replan).to be_empty
      expect(replan.sql_lines).to be_empty
      expect(replan.summary).to include('individual_no_shows' => 0, 'relay_no_shows' => 0)
    end

    it 'gives the same digest on unchanged data (the apply re-plans and compares it)' do
      flagged_mir('NP')
      first = described_class.new(season_id: meeting.season_id).plan
      second = described_class.new(season_id: meeting.season_id).plan
      expect(second.digest).to eq(first.digest)
      expect(second).not_to be_empty
    end

    it 'narrows a season to one meeting' do
      other_meeting = FactoryBot.create(:meeting, season: meeting.season)
      flagged_mir('NP')
      other = flagged_mir('NP', program: health_individual_program(other_meeting))
      expect(described_class.new(season_id: meeting.season_id).plan.summary).to include('individual_no_shows' => 2, 'meetings' => 2)

      plan = described_class.new(season_id: meeting.season_id, meeting_id: meeting.id).plan
      expect(plan.summary).to include('meeting_id' => meeting.id, 'individual_no_shows' => 1, 'meetings' => 1)
      expect(updated_ids(plan)).not_to include(other.id)
      expect(plan.subjects).to eq([{ 'type' => 'meeting', 'id' => meeting.id }])
      expect(described_class.new(meeting_id: meeting.id).plan.summary).to include('season_id' => meeting.season_id, 'individual_no_shows' => 1)
    end

    it 'gives errors without raising for invalid params' do
      expect(described_class.new.plan.errors).to eq([I18n.t('maintenance.operations.results_no_show_unflag.errors.no_target')])
      expect(described_class.new(season_id: -1).plan.errors).to eq([I18n.t('maintenance.errors.not_found', what: 'Season', id: -1)])
      expect(described_class.new(meeting_id: -1).plan.errors).to eq([I18n.t('maintenance.errors.not_found', what: 'Meeting', id: -1)])
      other_season = FactoryBot.create(:season)
      expect(described_class.new(season_id: other_season.id, meeting_id: meeting.id).plan.errors)
        .to eq([I18n.t('maintenance.operations.results_no_show_unflag.errors.other_season', id: meeting.id, season_id: other_season.id)])
    end
  end

  describe 'run attributes' do
    it 'names the script, subject and label after the scope' do
      season_op = described_class.new(season_id: meeting.season_id)
      meeting_op = described_class.new(season_id: meeting.season_id, meeting_id: meeting.id)
      expect(season_op).to have_attributes(file_base: "fix_no_shows-season_#{meeting.season_id}", subject: ['season', meeting.season_id],
                                           season_id: meeting.season_id)
      expect(meeting_op).to have_attributes(file_base: "fix_no_shows-meeting_#{meeting.id}", subject: ['meeting', meeting.id])
      expect(Outbox::Kinds.infer("0001-#{meeting_op.file_base}.sql")).to eq(described_class.outbox_kind)
      expect(season_op.label).to eq(I18n.t('maintenance.operations.results_no_show_unflag.label_season', id: meeting.season_id))
      expect(meeting_op.label).to eq(I18n.t('maintenance.operations.results_no_show_unflag.label_meeting', id: meeting.id))
      expect(described_class.new(meeting_id: meeting.id).season_id).to eq(meeting.season_id)
    end

    it 'suggests ranks.recompute on the same scope only when a rank was reset' do
      season_op = described_class.new(season_id: meeting.season_id)
      meeting_op = described_class.new(season_id: meeting.season_id, meeting_id: meeting.id)
      flagged_mir('NP', rank: 0)
      expect(season_op.follow_ups(season_op.plan)).to eq([])
      flagged_mir('NP', rank: 4)
      expect(season_op.follow_ups(season_op.plan)).to eq([{ 'operation_key' => 'ranks.recompute', 'params' => { 'season_id' => meeting.season_id } }])
      expect(meeting_op.follow_ups(meeting_op.plan)).to eq([{ 'operation_key' => 'ranks.recompute', 'params' => { 'meeting_id' => meeting.id } }])
    end

    it 'is registered with a checkbox confirmation, a fix script and the results health group, offered by no finding' do
      expect(Maintenance::Registry.fetch('results.no_show_unflag')).to eq(described_class)
      expect(described_class).to have_attributes(confirmation: :confirm, outbox_kind: 'fix', health_group: 'results', fixes: [],
                                                 bumps_db_generation: false)
      expect(described_class.form_fields.map(&:name)).to eq(%i[season_id meeting_id season_list])
    end
  end
end
