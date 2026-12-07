# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Fix::EmptyPrograms do
  let(:meeting) { FactoryBot.create(:meeting) }
  # The meeting holds results: its empty programs can go.
  let!(:mir) { health_add_mir(meeting) }

  def relay_program(meeting)
    event = FactoryBot.create(:meeting_event_relay, meeting_session: health_session(meeting))
    FactoryBot.create(:meeting_program_relay, meeting_event: event)
  end

  def scan(meetings = [meeting]) = described_class.new(meetings:).call

  describe '#call' do
    it 'lists the programs without individual result, relay result or entry, never the others' do
      empty = health_individual_program(meeting)
      with_entry = health_individual_program(meeting)
      FactoryBot.create(:meeting_entry, meeting_program: with_entry)
      with_relay = relay_program(meeting)
      FactoryBot.create(:meeting_relay_result, meeting_program: with_relay)

      result = scan
      expect(result.rows.map(&:id)).to eq([empty.id])
      expect(result.to_delete.map(&:id)).to eq([empty.id])
      expect(result.kept).to eq('laps' => [], 'staged' => [], 'no_results' => [])
      expect(result.rows.first).to have_attributes(meeting_id: meeting.id, event: empty.event_type.code,
                                                   category: empty.category_type.code, gender: empty.gender_type.code)
      expect(result.rows.first.text).to eq("#{empty.event_type.code} #{empty.category_type.code} #{empty.gender_type.code}")
    end

    it 'keeps the empty programs with laps, the staged ones and those of a meeting without results, with their reason' do
      with_laps = health_individual_program(meeting)
      FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: with_laps)
      staged = health_individual_program(meeting)
      FactoryBot.create(:data_import_meeting_individual_result, meeting_program_id: staged.id, phase_file_path: '/tmp/other-source.json')
      both = health_individual_program(meeting)
      FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: both)
      FactoryBot.create(:data_import_meeting_individual_result, meeting_program_id: both.id, phase_file_path: '/tmp/other-source.json')
      structure_only = FactoryBot.create(:meeting, season: meeting.season)
      waiting = health_individual_program(structure_only)

      result = scan([meeting, structure_only])
      expect(result.to_delete).to be_empty
      expect(result.kept.transform_values { |rows| rows.map(&:id) })
        .to eq('laps' => [with_laps.id, both.id], 'staged' => [staged.id], 'no_results' => [waiting.id])
    end

    it 'counts a relay result as a result of the meeting' do
      relay_only = FactoryBot.create(:meeting, season: meeting.season)
      FactoryBot.create(:meeting_relay_result, meeting_program: relay_program(relay_only))
      empty = health_individual_program(relay_only)
      expect(scan([relay_only]).to_delete.map(&:id)).to eq([empty.id])
    end

    it 'scans only the meetings given, and nothing without meetings' do
      other = FactoryBot.create(:meeting, season: meeting.season)
      health_add_mir(other)
      health_individual_program(other)
      empty = health_individual_program(meeting)
      expect(scan.to_delete.map(&:id)).to eq([empty.id])
      expect(scan([]).rows).to be_empty
    end
  end

  describe '.season_ids' do
    it 'lists the seasons holding an empty program, never a season whose programs all hold something' do
      clean_season = FactoryBot.create(:season)
      health_add_mir(FactoryBot.create(:meeting, season: clean_season))
      health_individual_program(meeting)
      ids = described_class.season_ids
      expect(ids).to include(meeting.season_id)
      expect(ids).not_to include(clean_season.id)
      expect(ids).to eq(ids.sort)
    end
  end

  describe '#statements' do
    it 'writes per meeting a comment line and the guarded DELETE of the commit sweeper for each program' do
      first = health_individual_program(meeting)
      second = health_individual_program(meeting)
      lines = scan.statements
      expect(lines.first).to eq("-- Meeting #{meeting.id} '#{meeting.description.squish}': 2 empty programs")
      expect(lines.drop(1)).to eq([first, second].map { |program| Import::Committers::ProgramSweeper.delete_sql(program.id) })
    end

    it 'deletes exactly the programs to delete when they run, and nothing on a replay after a reference appeared' do
      empty = health_individual_program(meeting)
      revived = health_individual_program(meeting)
      kept = health_individual_program(meeting)
      FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: kept)
      statements = scan.statements.grep(/\ADELETE /)
      FactoryBot.create(:meeting_entry, meeting_program: revived) # a reference appears after the scan

      connection = ActiveRecord::Base.connection
      expect(statements.sum { |sql| connection.delete(sql) }).to eq(1)
      expect(GogglesDb::MeetingProgram.where(id: [empty.id, revived.id, kept.id, mir.meeting_program_id]).pluck(:id))
        .to contain_exactly(revived.id, kept.id, mir.meeting_program_id)
      expect(statements.sum { |sql| connection.delete(sql) }).to eq(0)
    end
  end
end
