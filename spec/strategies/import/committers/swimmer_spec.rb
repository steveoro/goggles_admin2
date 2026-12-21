# frozen_string_literal: true

require 'rails_helper'
require 'securerandom'

RSpec.describe Import::Committers::Swimmer do
  let(:stats) do
    {
      swimmers_created: 0,
      swimmers_updated: 0,
      errors: []
    }
  end
  let(:logger) { Import::PhaseCommitLogger.new(log_path: '/tmp/test.log') }
  let(:sql_log) { [] }
  let(:committer) { described_class.new(stats: stats, logger: logger, sql_log: sql_log) }

  describe '#commit' do
    context 'with mixed-case names on create' do
      let(:token) { SecureRandom.hex(2) }
      let(:mixed_last_name) { "de roSa#{token}" }
      let(:mixed_first_name) { "mArio#{token}" }
      let(:mixed_complete_name) { "#{mixed_last_name} #{mixed_first_name}" }
      let(:expected_last_name) { mixed_last_name.mb_chars.upcase.to_s }
      let(:expected_first_name) { mixed_first_name.mb_chars.upcase.to_s }
      let(:expected_complete_name) { mixed_complete_name.mb_chars.upcase.to_s }
      let(:swimmer_attrs) do
        {
          'key' => "M|#{mixed_last_name}|#{mixed_first_name}|1980",
          'last_name' => mixed_last_name,
          'first_name' => mixed_first_name,
          'complete_name' => mixed_complete_name,
          'year_of_birth' => 1980,
          'gender_type_id' => GogglesDb::GenderType.find_by(code: 'M')&.id || GogglesDb::GenderType.first&.id
        }
      end

      it 'stores uppercase swimmer names and logs uppercase SQL INSERT values' do
        new_id = committer.commit(swimmer_attrs)
        created = GogglesDb::Swimmer.find(new_id)

        expect(created.last_name).to eq(expected_last_name)
        expect(created.first_name).to eq(expected_first_name)
        expect(created.complete_name).to eq(expected_complete_name)
        expect(stats[:swimmers_created]).to eq(1)
        expect(stats[:errors]).to be_empty
        expect(sql_log.last).to include("'#{expected_last_name}'")
        expect(sql_log.last).to include("'#{expected_first_name}'")
        expect(sql_log.last).to include("'#{expected_complete_name}'")
      ensure
        GogglesDb::Swimmer.find_by(id: new_id)&.destroy
      end
    end

    context 'with mixed-case names on update' do
      let(:existing_swimmer) { FactoryBot.create(:swimmer) }
      let(:mixed_last_name) { 'de roSa' }
      let(:mixed_first_name) { 'mArio' }
      let(:mixed_complete_name) { "#{mixed_last_name} #{mixed_first_name}" }
      let(:expected_last_name) { mixed_last_name.mb_chars.upcase.to_s }
      let(:expected_first_name) { mixed_first_name.mb_chars.upcase.to_s }
      let(:expected_complete_name) { mixed_complete_name.mb_chars.upcase.to_s }
      let(:swimmer_attrs) do
        {
          'key' => "M|#{mixed_last_name}|#{mixed_first_name}|#{existing_swimmer.year_of_birth}",
          'swimmer_id' => existing_swimmer.id,
          'last_name' => mixed_last_name,
          'first_name' => mixed_first_name,
          'complete_name' => mixed_complete_name,
          'year_of_birth' => existing_swimmer.year_of_birth,
          'gender_type_id' => existing_swimmer.gender_type_id
        }
      end

      before(:each) do
        existing_swimmer.update_columns( # rubocop:disable Rails/SkipsModelValidations
          last_name: mixed_last_name,
          first_name: mixed_first_name,
          complete_name: mixed_complete_name,
          updated_at: Time.current
        )
      end

      it 'stores uppercase swimmer names and logs uppercase SQL UPDATE values' do # rubocop:disable RSpec/MultipleExpectations
        result = committer.commit(swimmer_attrs)

        expect(result).to eq(existing_swimmer.id)
        expect(existing_swimmer.reload.last_name).to eq(expected_last_name)
        expect(existing_swimmer.first_name).to eq(expected_first_name)
        expect(existing_swimmer.complete_name).to eq(expected_complete_name)
        expect(stats[:swimmers_updated]).to eq(1)
        expect(stats[:errors]).to be_empty
        expect(sql_log.last).to include("'#{expected_last_name}'")
        expect(sql_log.last).to include("'#{expected_first_name}'")
        expect(sql_log.last).to include("'#{expected_complete_name}'")
      ensure
        existing_swimmer.destroy
      end
    end

    context 'with a matched swimmer and names from the source' do
      let(:token) { SecureRandom.alphanumeric(6).upcase.tr('0-9', 'A-J') }
      let(:existing_swimmer) do
        FactoryBot.create(:swimmer, last_name: "MONDINELLI#{token}", first_name: 'ALESSANDRO', complete_name: "MONDINELLI#{token} ALESSANDRO",
                                    year_of_birth: 1990, year_guessed: false)
      end

      def commit_names(last_name, first_name, extra = {})
        committer.commit({ 'key' => "M|#{last_name}|#{first_name}|1990", 'swimmer_id' => existing_swimmer.id, 'last_name' => last_name,
                           'first_name' => first_name, 'complete_name' => "#{last_name} #{first_name}", 'year_of_birth' => 1990 }.merge(extra))
      end

      it 'never replaces the stored names with a name cut short by the source' do
        commit_names("MONDINELLI#{token}", 'ALESSAND')

        expect(existing_swimmer.reload).to have_attributes(last_name: "MONDINELLI#{token}", first_name: 'ALESSANDRO',
                                                           complete_name: "MONDINELLI#{token} ALESSANDRO")
        expect(stats[:swimmers_updated]).to eq(0)
        expect(sql_log).to be_empty
      end

      # (0.20.44) a bound card saved with its year field blank stores 0 (DataFix::SwimmersController): the model takes 0
      it 'never writes a missing year (0 or blank) onto the DB swimmer', :aggregate_failures do
        [0, '0', '', nil].each do |year|
          commit_names("MONDINELLI#{token}", 'ALESSANDRO', 'year_of_birth' => year)
          expect(existing_swimmer.reload.year_of_birth).to eq(1990)
        end
        expect(sql_log.grep(/year_of_birth/)).to be_empty
      end

      it 'still applies the other changes of a row with a cut name' do
        commit_names("MONDINELLI#{token}", 'ALESSAND', 'year_guessed' => true)

        expect(existing_swimmer.reload).to have_attributes(first_name: 'ALESSANDRO', year_guessed: true)
        expect(sql_log.last).not_to include('ALESSAND\'')
      end

      it 'completes a name stored cut short' do
        existing_swimmer.update_columns(first_name: 'ALESSAND', complete_name: "MONDINELLI#{token} ALESSAND") # rubocop:disable Rails/SkipsModelValidations

        commit_names("MONDINELLI#{token}", 'ALESSANDRO')

        expect(existing_swimmer.reload).to have_attributes(first_name: 'ALESSANDRO', complete_name: "MONDINELLI#{token} ALESSANDRO")
      end

      it 'still applies a real correction ("ROSI" => "ROSSI")' do
        existing_swimmer.update_columns(last_name: 'ROSI', first_name: "MARIO#{token}", complete_name: "ROSI MARIO#{token}") # rubocop:disable Rails/SkipsModelValidations

        commit_names('ROSSI', "MARIO#{token}")

        expect(existing_swimmer.reload).to have_attributes(last_name: 'ROSSI', complete_name: "ROSSI MARIO#{token}")
        expect(stats[:swimmers_updated]).to eq(1)
      end
    end
  end
end
