# frozen_string_literal: true

require 'rails_helper'

# The correction gate over a re-import that unflags a no-show stored as disqualified (Import::ResultOutcome): the flag
# and the note of the paired row are expected changes of the outcome, never a failed check. Meeting and LT4:
# DbComparisonFixture / DbComparisonLt4 ('neri': stored disqualified without a time); staging: CorrectionGateFixture.
RSpec.describe DataFix::CorrectionGate do
  include CorrectionGateFixture

  let!(:fixture) { build_comparison_meeting }
  let(:lt4) { comparison_lt4 }

  after(:each) { cleanup_gate_source! }

  def gate = described_class.new(pipeline: gate_pipeline).call

  def neri_row = staged_row(:neri)

  it 'passes with the flag and the note of the no-show counted as changed fields', :aggregate_failures do
    lt4_row(lt4, :neri).merge!('disqualified' => false, 'status' => 'NP')
    prepare_gate_source!(lt4:)
    neri_row.update!(disqualified: false, notes: 'NP')

    result = gate
    expect(result.status).to eq('pass')
    expect(result.failed_checks).to be_empty
    expect(result.outcome['individual']).to include('updated' => 7, 'changed' => 1, 'created' => 0, 'deleted' => 0)
    expect(result.outcome['individual']['by_field']).to eq('disqualified' => 1, 'dsq_notes' => 1)
  end

  it 'counts a note change alone when the DB already stores the no-show unflagged', :aggregate_failures do
    GogglesDb::MeetingIndividualResult.where(id: fixture[:mirs].fetch(:neri).id).update_all(disqualified: false) # rubocop:disable Rails/SkipsModelValidations
    lt4_row(lt4, :neri).merge!('disqualified' => false, 'status' => 'Assente')
    prepare_gate_source!(lt4:)
    neri_row.update!(disqualified: false, notes: 'Assente')

    result = gate
    expect(result.status).to eq('pass')
    expect(result.outcome['individual']['by_field']).to eq('dsq_notes' => 1)
  end

  it 'counts the clearing of a stored note on a row the source carries without one' do
    GogglesDb::MeetingIndividualResult.where(id: fixture[:mirs].fetch(:neri).id).update_all(disqualified: false, disqualification_notes: 'NP') # rubocop:disable Rails/SkipsModelValidations
    lt4_row(lt4, :neri)['disqualified'] = false
    prepare_gate_source!(lt4:)
    neri_row.update!(disqualified: false, notes: nil)

    expect(gate.outcome['individual']['by_field']).to eq('dsq_notes' => 1)
  end
end
