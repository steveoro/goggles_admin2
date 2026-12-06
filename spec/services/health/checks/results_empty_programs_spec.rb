# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Health::Checks::Results: results.empty_programs' do # rubocop:disable RSpec/DescribeClass
  let(:season) { closed_health_season }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:findings) do
    Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                           .select { |finding| finding.check_key == 'results.empty_programs' }
  end

  it 'reports the programs without results, relay results and entries, one finding per meeting (severity info)' do
    empty = health_individual_program(meeting)
    other = health_individual_program(meeting)
    health_add_mir(meeting) # (its own, filled program)
    expect(findings.size).to eq(1)
    expect(findings.first).to have_attributes(severity: 'info', subject_id: meeting.id)
    expect(findings.first.payload).to include('programs' => 2, 'program_ids' => [empty.id, other.id])
    expect(findings.first.payload['items'].first).to include('id' => empty.id)
    expect(findings.first.title_args).to include('count' => 2)
  end

  it 'does not report programs holding a MIR, an MRR or an entry' do
    mir = health_add_mir(meeting)
    mrr = health_add_mrr(meeting)
    expect(mir.meeting_program_id).to be_present
    expect(mrr.meeting_program_id).to be_present
    entry_program = health_individual_program(meeting)
    FactoryBot.create(:meeting_entry, meeting_program: entry_program)
    expect(findings).to be_empty
  end
end
