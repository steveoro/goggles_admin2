# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::LapSweeper do
  subject(:sweeper) { described_class.new(sql_log:, stats:, logger:) }

  let(:sql_log) { [] }
  let(:stats) { { laps_swept: 0 } }
  let(:logger) { Import::PhaseCommitLogger.new(log_path: '/tmp/lap-sweeper-spec.log') }
  let(:mir) { FactoryBot.create(:meeting_individual_result) }

  def add_lap(length, seconds: 0, seconds_from_start: seconds)
    FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: mir.meeting_program, swimmer: mir.swimmer, team: mir.team,
                            length_in_meters: length, minutes: 0, seconds:, hundredths: 0, minutes_from_start: 0,
                            seconds_from_start:, hundredths_from_start: 0)
  end

  def lengths = GogglesDb::Lap.unscoped.where(meeting_individual_result_id: mir.id).order(:length_in_meters).pluck(:length_in_meters)

  describe '.timed_lengths' do
    it 'lists the lengths of the staged laps with a delta or a cumulative time' do
      laps = [
        FactoryBot.build(:data_import_lap, length_in_meters: 50, minutes: 0, seconds: 15, hundredths: 0, seconds_from_start: 15),
        FactoryBot.build(:data_import_lap, length_in_meters: 100, minutes: 0, seconds: 0, hundredths: 0, minutes_from_start: 0,
                                           seconds_from_start: 31, hundredths_from_start: 0),
        FactoryBot.build(:data_import_lap, length_in_meters: 150, minutes: 0, seconds: 0, hundredths: 0, minutes_from_start: 0,
                                           seconds_from_start: 0, hundredths_from_start: 0)
      ]

      expect(described_class.timed_lengths(laps)).to eq([50, 100])
    end
  end

  describe '#sweep!' do
    it 'deletes the zero-time laps of a length the source does not time, logging the guarded DELETE', :aggregate_failures do
      add_lap(50, seconds: 15)
      zero = add_lap(100)
      add_lap(150, seconds: 0, seconds_from_start: 46) # (a cumulative time: kept)

      expect(sweeper.sweep!(mir.id => [50])).to eq(1)

      expect(lengths).to eq([50, 150])
      expect(stats[:laps_swept]).to eq(1)
      expect(sql_log.sole).to eq("DELETE FROM `laps` WHERE `id` IN (#{zero.id}) AND `meeting_individual_result_id` = #{mir.id} " \
                                 "AND #{described_class::ZERO_TIME_SQL};")
    end

    it 'keeps a zero-time lap of a length the source times (the lap committer updates it)' do
      add_lap(50)

      expect(sweeper.sweep!(mir.id => [50])).to eq(0)
      expect(lengths).to eq([50])
    end

    it 'deletes every zero-time lap when the source times no lap' do
      add_lap(50)
      add_lap(100)

      sweeper.sweep!(mir.id => [])
      expect(lengths).to be_empty
    end
  end
end
