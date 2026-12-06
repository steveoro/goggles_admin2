# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Health::Checks::Results: results.cross_program_duplicates' do # rubocop:disable RSpec/DescribeClass
  let(:season) { closed_health_season }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:event) { FactoryBot.create(:meeting_event_individual, meeting_session: health_session(meeting)) }
  let(:swimmer) { FactoryBot.create(:swimmer) }
  let(:findings) do
    Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                           .select { |finding| finding.check_key == 'results.cross_program_duplicates' }
  end

  it 'reports one finding per meeting for a swimmer in two programs of the same event' do
    programs = FactoryBot.create_list(:meeting_program_individual, 2, meeting_event: event)
    results = programs.map { |program| FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer:, rank: 3) }
    expect(findings.size).to eq(1)
    finding = findings.first
    expect(finding).to have_attributes(severity: 'error', subject_type: 'meeting', subject_id: meeting.id, identity: "meeting:#{meeting.id}")
    expect(finding.title_args).to include('id' => meeting.id, 'count' => 1)
    group = finding.payload['swimmers'].first
    expect(finding.payload).to include('groups' => 1, 'results' => 2)
    expect(group).to include('swimmer_id' => swimmer.id, 'swimmer_name' => swimmer.complete_name)
    expect(group['results'].pluck('id')).to match_array(results.map(&:id))
    expect(group['results'].first.keys).to include('category', 'gender', 'time', 'rank', 'disqualified')
  end

  it 'reports nothing for the same swimmer in two different events, or twice in one program' do
    health_add_mir(meeting, swimmer:)
    health_add_mir(meeting, swimmer:)
    program = health_individual_program(meeting)
    2.times { FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer:) }
    expect(findings).to be_empty
  end

  it 'reads the database without writing' do
    FactoryBot.create_list(:meeting_program_individual, 2, meeting_event: event)
    statements = primary_db_statements { findings }
    expect(statements.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
  end
end
