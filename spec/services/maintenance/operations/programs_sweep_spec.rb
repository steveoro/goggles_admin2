# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Maintenance::Operations::ProgramsSweep do
  let(:meeting) { FactoryBot.create(:meeting) }
  let!(:mir) { health_add_mir(meeting) }

  # Runs the DELETE statements of +plan+ (never its transaction control: the example runs inside a test transaction);
  # returns the number of programs they deleted.
  def run_deletes(plan)
    connection = ActiveRecord::Base.connection
    delete_statements(plan).sum { |statement| connection.delete(statement) }
  end

  # The DELETE statements of +plan+ (each one several lines long).
  def delete_statements(plan) = plan.sql_lines.grep(/\ADELETE /)

  # The program ids named by the DELETEs of +plan+.
  def deleted_ids(plan) = delete_statements(plan).map { |statement| statement[/WHERE `id` = (\d+)/, 1].to_i }

  describe '#plan' do
    context 'with empty programs to delete and to keep' do
      let!(:empty) { [health_individual_program(meeting), health_individual_program(meeting)] }
      let!(:with_laps) do
        program = health_individual_program(meeting)
        FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: program)
        program
      end
      let(:operation) { described_class.new(season_id: meeting.season_id) }

      it 'lists the programs to delete per meeting and the ones kept per reason, without writing' do
        plan = nil
        expect(primary_db_statements { plan = operation.plan }.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
        expect(plan).not_to be_blocked
        expect(plan).to have_attributes(season_id: meeting.season_id, health_group: 'results', subjects: [{ 'type' => 'season', 'id' => meeting.season_id }])
        texts = empty.map { |program| "#{program.event_type.code} #{program.category_type.code} #{program.gender_type.code}" }
        expect(plan.summary).to include(
          'season_id' => meeting.season_id, 'meetings' => 1, 'empty_programs' => 2,
          'programs_by_meeting' => [{ 'meeting_id' => meeting.id, 'meeting' => meeting.description.squish, 'programs' => 2, 'items' => texts }],
          'programs_kept' => { 'laps' => 1, 'staged' => 0, 'no_results' => 0 },
          'programs_kept_list' => { 'laps' => [{ 'id' => with_laps.id, 'meeting_id' => meeting.id, 'program' => kind_of(String) }] }
        )
        expect(plan.warnings).to eq([I18n.t('maintenance.operations.programs_sweep.warnings.laps', count: 1)])
        expect(operation.captured_output).to include('2 empty programs to delete', "- Meeting #{meeting.id}", texts.first, 'Kept (laps): 1')
      end

      it 'writes the guarded DELETE of each program to delete, in one transaction' do
        plan = operation.plan
        expect(plan.write_statements_count).to eq(2)
        expect(deleted_ids(plan)).to eq(empty.map(&:id))
        expect(delete_statements(plan)).to all(include('AND NOT EXISTS (SELECT 1 FROM `laps` WHERE `meeting_program_id` = '))
        expect(plan.sql_lines.first).to start_with("-- Data health, delete empty programs: season_id=#{meeting.season_id}, meeting_id=-; 2 programs")
        expect(plan.sql_lines).to include('START TRANSACTION;', 'COMMIT;')
        expect(Maintenance::ScriptBlocks.split(plan.sql_lines).size).to eq(1)
      end

      it 'deletes exactly the programs to delete when its DELETEs run' do
        plan = operation.plan
        expect(run_deletes(plan)).to eq(2)
        expect(GogglesDb::MeetingProgram.where(id: empty.map(&:id))).to be_empty
        expect(GogglesDb::MeetingProgram.where(id: [with_laps.id, mir.meeting_program_id]).count).to eq(2)
      end
    end

    it 'writes an idempotent script: replayed it deletes nothing, and the next dry run has nothing to do' do
      health_individual_program(meeting)
      plan = described_class.new(season_id: meeting.season_id).plan
      expect(run_deletes(plan)).to eq(1)
      expect(run_deletes(plan)).to eq(0)
      replan = described_class.new(season_id: meeting.season_id).plan
      expect(replan).to be_empty
      expect(replan.sql_lines).to be_empty
      expect(replan.summary).to include('empty_programs' => 0, 'meetings' => 0)
    end

    it 'gives the same digest on unchanged data (the apply re-plans and compares it)' do
      health_individual_program(meeting)
      first = described_class.new(season_id: meeting.season_id).plan
      second = described_class.new(season_id: meeting.season_id).plan
      expect(second.digest).to eq(first.digest)
      expect(second).not_to be_empty
    end

    it 'narrows a season to one meeting' do
      other_meeting = FactoryBot.create(:meeting, season: meeting.season)
      health_add_mir(other_meeting)
      health_individual_program(meeting)
      other = health_individual_program(other_meeting)
      expect(described_class.new(season_id: meeting.season_id).plan.summary).to include('empty_programs' => 2, 'meetings' => 2)

      plan = described_class.new(season_id: meeting.season_id, meeting_id: meeting.id).plan
      expect(plan.summary).to include('meeting_id' => meeting.id, 'empty_programs' => 1, 'meetings' => 1)
      expect(deleted_ids(plan)).not_to include(other.id)
      expect(plan.subjects).to eq([{ 'type' => 'meeting', 'id' => meeting.id }])
      expect(described_class.new(meeting_id: meeting.id).plan.summary).to include('season_id' => meeting.season_id, 'empty_programs' => 1)
    end

    it 'gives errors without raising for invalid params' do
      expect(described_class.new.plan.errors).to eq([I18n.t('maintenance.operations.programs_sweep.errors.no_target')])
      expect(described_class.new(season_id: -1).plan.errors).to eq([I18n.t('maintenance.errors.not_found', what: 'Season', id: -1)])
      expect(described_class.new(meeting_id: -1).plan.errors).to eq([I18n.t('maintenance.errors.not_found', what: 'Meeting', id: -1)])
      other_season = FactoryBot.create(:season)
      expect(described_class.new(season_id: other_season.id, meeting_id: meeting.id).plan.errors)
        .to eq([I18n.t('maintenance.operations.programs_sweep.errors.other_season', id: meeting.id, season_id: other_season.id)])
    end

    context 'with a season list' do
      let(:other_season) { FactoryBot.create(:season) }
      let(:other_meeting) { FactoryBot.create(:meeting, season: other_season) }
      let(:ids) { [meeting.season_id, other_season.id].sort }

      before(:each) do
        health_add_mir(other_meeting)
        health_individual_program(meeting)
        health_individual_program(other_meeting)
        health_individual_program(other_meeting)
      end

      it 'sweeps every season listed, in one script, with the counts per season' do
        operation = described_class.new(season_list: "#{ids.last}, #{ids.first}")
        plan = operation.plan
        expect(plan).not_to be_blocked
        expect(plan.summary).to include('season_ids' => ids.join(', '), 'meetings' => 2, 'empty_programs' => 3,
                                        'programs_by_season' => { meeting.season_id.to_s => 1, other_season.id.to_s => 2 })
        expect(plan.subjects).to eq(ids.map { |id| { 'type' => 'season', 'id' => id } })
        expect(plan.season_id).to be_nil
        expect(plan.sql_lines.first).to start_with("-- Data health, delete empty programs: season_id=#{ids.join(',')}, meeting_id=-; 3 programs")
        expect(operation.captured_output).to start_with("Seasons #{ids.join(', ')}: 3 empty programs to delete")
        expect(operation).to have_attributes(season_id: nil, health_season_ids: ids, subject: nil,
                                             file_base: "purge_empty_programs-seasons_#{ids.join('_')}",
                                             label: I18n.t('maintenance.operations.programs_sweep.label_seasons', ids: ids.join(', ')))
      end

      it 'adds the season id to the list, and reads commas, semicolons and spaces' do
        operation = described_class.new(season_id: meeting.season_id, season_list: " #{other_season.id};#{meeting.season_id} ")
        expect(operation.plan.summary).to include('season_ids' => ids.join(', '), 'empty_programs' => 3)
        one = described_class.new(season_id: meeting.season_id, season_list: meeting.season_id.to_s)
        expect(one).to have_attributes(season_id: meeting.season_id, subject: ['season', meeting.season_id])
        expect(one.plan.summary).to include('season_id' => meeting.season_id, 'empty_programs' => 1)
      end

      it 'refuses a malformed list, a list with a meeting and a season it does not find' do
        expect(described_class.new(season_list: '262, x').plan.errors).to eq([I18n.t('maintenance.errors.season_list')])
        expect(described_class.new(season_list: other_season.id.to_s, meeting_id: meeting.id).plan.errors)
          .to eq([I18n.t('maintenance.errors.season_list_with_meeting')])
        expect(described_class.new(season_list: "#{other_season.id} -1 999999999").plan.errors)
          .to eq([I18n.t('maintenance.errors.season_list')])
        expect(described_class.new(season_list: "#{other_season.id} 999999999").plan.errors)
          .to eq([I18n.t('maintenance.errors.not_found', what: 'Season', id: '999999999')])
      end
    end
  end

  describe 'run attributes' do
    it 'names the script, subject and label after the scope' do
      season_op = described_class.new(season_id: meeting.season_id)
      meeting_op = described_class.new(season_id: meeting.season_id, meeting_id: meeting.id)
      expect(season_op).to have_attributes(file_base: "purge_empty_programs-season_#{meeting.season_id}", subject: ['season', meeting.season_id],
                                           season_id: meeting.season_id)
      expect(meeting_op).to have_attributes(file_base: "purge_empty_programs-meeting_#{meeting.id}", subject: ['meeting', meeting.id])
      expect(Outbox::Kinds.infer("0001-#{meeting_op.file_base}.sql")).to eq(described_class.outbox_kind)
      expect(season_op.label).to eq(I18n.t('maintenance.operations.programs_sweep.label_season', id: meeting.season_id))
      expect(meeting_op.label).to eq(I18n.t('maintenance.operations.programs_sweep.label_meeting', id: meeting.id))
      expect(described_class.new(meeting_id: meeting.id).season_id).to eq(meeting.season_id)
    end

    it 'is registered with a checkbox confirmation, a purge script, the results health group and the empty programs finding' do
      expect(Maintenance::Registry.fetch('programs.sweep')).to eq(described_class)
      expect(described_class).to have_attributes(confirmation: :confirm, outbox_kind: 'purge', health_group: 'results',
                                                 fixes: %w[results.empty_programs], bumps_db_generation: true, season_wide?: true)
      expect(described_class.form_fields.map(&:name)).to eq(%i[season_id meeting_id season_list])
      expect(Maintenance::Registry.for_check('results.empty_programs')).to eq([described_class])
    end

    it 'prefills the form opened from /operations with the seasons holding empty programs' do
      allow(Fix::EmptyPrograms).to receive(:season_ids).and_return([172, 262])
      expect(described_class.form_defaults).to eq('season_list' => '172, 262')
      allow(Fix::EmptyPrograms).to receive(:season_ids).and_return([])
      expect(described_class.form_defaults).to eq({})
    end

    it 'is prefilled from an empty programs finding with its season and meeting' do
      finding = instance_double(Ops::HealthFinding, season_id: meeting.season_id, payload: { 'meeting_id' => meeting.id })
      expect(described_class.params_from_finding(finding)).to eq('season_id' => meeting.season_id, 'meeting_id' => meeting.id)
    end
  end
end
