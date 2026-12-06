# frozen_string_literal: true

require 'rails_helper'

# Import::Committers::RelayBindingGuard with the planned relay corrections (plan phase C3, Import::Committers::
# RelayOverwrite#reassigned_ids): a stored relay leaving its program by a correction counts as bound.
RSpec.describe Import::Committers::RelayBindingGuard do
  let(:source_path) { '/tmp/relay-binding-guard-reassign-lt4.json' }
  let(:existing) { FactoryBot.create(:meeting_relay_result) }
  let(:program_id) { existing.meeting_program_id }
  let(:team_id) { existing.team_id }

  def stage(key, mrr_id: nil, program: program_id)
    FactoryBot.create(:data_import_meeting_relay_result, import_key: key, phase_file_path: source_path, meeting_relay_result_id: mrr_id,
                                                         team_id:, meeting_program_id: program, meeting_program_key: '1-S4X50SL-160-199-F')
  end

  it 'does not count a stored relay a correction moves away as free in the program it leaves', :aggregate_failures do
    other_program = FactoryBot.create(:meeting_program, meeting_event: existing.meeting_program.meeting_event)
    rows = [stage('k-new')]
    corrected = stage('k-moved', program: other_program.id)

    plain = described_class.new(source_path:)
    expect(plain.problems_for_program(program_id, rows)).to contain_exactly(include(import_key: 'k-new', details: include('ambiguous relay binding')))

    guard = described_class.new(source_path:, reassigned: { existing.id => corrected.import_key })
    expect(guard.problems_for_program(program_id, rows)).to be_empty
    expect(guard.problems_for_program(other_program.id, [corrected])).to be_empty
  end

  it 'refuses a stored relay bound by a staged relay and corrected by another one (bound twice)' do
    rows = [stage('k-a', mrr_id: existing.id)]
    guard = described_class.new(source_path:, reassigned: { existing.id => 'k-b' })

    expect(guard.problems_for_program(program_id, rows))
      .to contain_exactly(include(import_key: 'k-a', details: "existing relay #{existing.id} bound by 2 staged relays: k-a, k-b"))
  end
end
