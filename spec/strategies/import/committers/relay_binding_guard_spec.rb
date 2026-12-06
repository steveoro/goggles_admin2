# frozen_string_literal: true

require 'rails_helper'

# The commit side of the relay binding (0.10.128): an existing relay bound twice, or an unbound staged relay while its
# program holds a relay of the same team no staged relay binds, are refused before any write.
RSpec.describe Import::Committers::RelayBindingGuard do
  subject(:guard) { described_class.new(source_path:) }

  let(:source_path) { '/tmp/relay-binding-guard-lt4.json' }
  let(:existing) { FactoryBot.create(:meeting_relay_result) }
  let(:program_id) { existing.meeting_program_id }
  let(:team_id) { existing.team_id }

  def stage(key, mrr_id: nil, team: team_id, program: program_id)
    FactoryBot.create(:data_import_meeting_relay_result, import_key: key, phase_file_path: source_path, meeting_relay_result_id: mrr_id,
                                                         team_id: team, meeting_program_id: program, meeting_program_key: '1-S4X50SL-160-199-F')
  end

  it 'accepts a bound relay and a relay of a team the program does not hold (a create)' do
    rows = [stage('k-a', mrr_id: existing.id), stage('k-b', team: FactoryBot.create(:team).id)]

    expect(guard.problems_for_program(program_id, rows)).to be_empty
    expect(guard.problems).to be_empty
  end

  it 'refuses an unbound relay while the program holds an unbound relay of its team (ambiguous)' do
    rows = [stage('k-a')]

    expect(guard.problems_for_program(program_id, rows))
      .to contain_exactly(include(import_key: 'k-a', details: include("existing relays #{existing.id}", 'ambiguous relay binding')))
    expect(guard.problems.size).to eq(1)
  end

  it 'refuses an existing relay bound by two staged relays (reported once, for the first key)' do
    rows = [stage('k-a', mrr_id: existing.id), stage('k-a#2', mrr_id: existing.id)]

    expect(guard.problems_for_program(program_id, rows))
      .to contain_exactly(include(import_key: 'k-a', details: "existing relay #{existing.id} bound by 2 staged relays: k-a, k-a#2"))
  end
end
