# frozen_string_literal: true

require 'rails_helper'

# A perfect (auto-fixable) match is in the program of the staged row (0.10.121): a same-category result of the other
# gender is a category correction, paired by the overwrite reconciler.
RSpec.describe Import::Verification::ResultDuplicateChecker do
  subject(:checker) { described_class.new }

  let(:existing) { FactoryBot.create(:meeting_individual_result, minutes: 0, seconds: 30, hundredths: 0) }
  let(:program) { existing.meeting_program }
  let(:other_gender) { program.gender_type.male? ? GogglesDb::GenderType.female : GogglesDb::GenderType.male }
  let(:other_program) do
    FactoryBot.create(:meeting_program, meeting_event: program.meeting_event, category_type: program.category_type, gender_type: other_gender)
  end

  def check(meeting_program_id:, program_key: nil)
    checker.check_individual(swimmer_id: existing.swimmer_id, meeting_program_id:, meeting_program_key: program_key,
                             meeting_id: program.meeting_event.meeting_session.meeting_id, team_id: existing.team_id,
                             timing: { minutes: 0, seconds: 30, hundredths: 0 }, season_id: program.category_type.season_id)
  end

  it 'never puts a same-category result of another program in the perfect tier', :aggregate_failures do
    result = check(meeting_program_id: other_program.id)

    expect(result[:perfect_matches]).to be_empty
    expect(result[:category_corrections].pluck('id')).to eq([existing.id])
    expect(result[:category_corrections].first['same_category']).to be(true)
  end

  it 'reads the program from the staged key when the row has no program id', :aggregate_failures do
    session_order = program.meeting_event.meeting_session.session_order
    key = [session_order, program.meeting_event.event_type.code, program.category_type.code].join('-')

    expect(check(meeting_program_id: nil, program_key: "#{key}-#{program.gender_type.code}")[:perfect_matches].pluck('id'))
      .to eq([existing.id])
    expect(check(meeting_program_id: nil, program_key: "#{key}-#{other_gender.code}")[:perfect_matches]).to be_empty
  end
end
