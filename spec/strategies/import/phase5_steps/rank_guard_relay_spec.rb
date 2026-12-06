# frozen_string_literal: true

require 'rails_helper'

# Import::Phase5Steps::RankGuard with the relay overwrite block (plan phase C3): a stored relay leaving its program by
# a correction (correction on) or a deletion (purge on) is carried by the source, as a bound one is.
RSpec.describe Import::Phase5Steps::RankGuard do
  include_context 'with a relay overwrite fixture'

  let(:other_team) { FactoryBot.create(:team) }
  let!(:leaving) { store_relay('160-199', "2'50.00") }
  let!(:staged) { stage_relay('160-199', "2'40.00", team_record: other_team) }

  def block(action, correction: true, purge: false)
    { 'correction_enabled' => correction, 'purge_enabled' => purge,
      'snapshot' => { 'version' => DataFix::RelayResultOverwriteReconciler::SNAPSHOT_VERSION,
                      'candidates' => [{ 'id' => leaving.id, 'action' => action, 'target_state' => 'target_unbound' }] } }
  end

  def missing(relay_overwrite)
    described_class.new(staged: { 'individual' => [], 'relay' => [staged] }, overwrite: nil, relay_overwrite:).missing_ids('relay', [staged])
  end

  it 'counts an unbound stored relay of the program as missing without a relay block' do
    expect(missing(nil)).to eq([leaving.id])
  end

  it 'carries a stored relay the relay block moves (correction on) or deletes (purge on)', :aggregate_failures do
    expect(missing(block('correct'))).to be_empty
    expect(missing(block('delete', purge: true))).to be_empty
  end

  it 'still counts it while its mode is off, or when it is kept', :aggregate_failures do
    expect(missing(block('correct', correction: false))).to eq([leaving.id])
    expect(missing(block('delete'))).to eq([leaving.id])
    expect(missing(block('keep'))).to eq([leaving.id])
  end

  it 'never reads the individual block for the relays' do
    guard = described_class.new(staged: { 'individual' => [], 'relay' => [staged] }, overwrite: block('correct'))

    expect(guard.missing_ids('relay', [staged])).to eq([leaving.id])
  end
end
