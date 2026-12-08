# frozen_string_literal: true

require 'rails_helper'

# Meeting 20158 (2026-12-08): two Phase 3 keys (twins DODARO ANDREA and DODARO MATTEO, same team and year) were both
# bound to ANDREA's swimmer id by the solver; saving MATTEO as a new swimmer cascaded by that id and moved ANDREA's
# staged results to MATTEO. The cascade must only touch the rows of the swimmer being saved.
RSpec.describe DataFix::SwimmerCascade do
  let(:source_path) { "/tmp/swimmer_cascade_spec_#{SecureRandom.hex(4)}-lt4.json" }
  let(:season) { FactoryBot.create(:season) }
  let(:team) { FactoryBot.create(:team) }
  let(:shared_swimmer) { FactoryBot.create(:swimmer) }
  let(:andrea_key) { 'M|DODARO|ANDREA|2002|asd Anzianotti Nuoto' }
  let(:matteo_key) { 'M|DODARO|MATTEO|2002|asd Anzianotti Nuoto' }

  def create_mir(program_key, swimmer_key, swimmer_id)
    GogglesDb::DataImportMeetingIndividualResult.create!(
      import_key: GogglesDb::DataImportMeetingIndividualResult.build_import_key(program_key, swimmer_key.presence || "id-#{swimmer_id}"),
      meeting_program_key: program_key, phase_file_path: source_path, swimmer_id:, swimmer_key:,
      team_id: team.id, team_key: team.editable_name
    )
  end

  def cascade_matteo_as_new!(other_swimmer_keys: [andrea_key])
    described_class.cascade_swimmer_to_data_import_rows(
      source_path:, old_swimmer_key: matteo_key, canonical_swimmer_key: matteo_key,
      old_swimmer_id: shared_swimmer.id, new_swimmer_id: nil, season_id: season.id, phase3_badges: [],
      other_swimmer_keys:
    )
  end

  after(:each) do
    GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).delete_all
    GogglesDb::DataImportLap.where(phase_file_path: source_path).delete_all
    GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).delete_all
    GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).delete_all
  end

  context 'when two Phase 3 keys share one swimmer id and one of them is saved as a new swimmer' do
    let!(:andrea_50sl) { create_mir('1-50SL-M25-M', andrea_key, shared_swimmer.id) }
    let!(:andrea_50ra) { create_mir('1-50RA-M25-M', andrea_key, shared_swimmer.id) }
    let!(:matteo_50sl) { create_mir('1-50SL-M25-M', matteo_key, shared_swimmer.id) }
    let!(:matteo_200mi) { create_mir('1-200MI-M25-M', matteo_key, shared_swimmer.id) }
    let!(:andrea_lap) do
      GogglesDb::DataImportLap.create!(import_key: "#{andrea_50ra.import_key}-25", parent_import_key: andrea_50ra.import_key,
                                       meeting_individual_result_key: andrea_50ra.import_key, phase_file_path: source_path,
                                       length_in_meters: 25)
    end
    let!(:andrea_relay_leg) do
      relay = GogglesDb::DataImportMeetingRelayResult.create!(import_key: '1-S4X50SL-M100-M/Anzianotti/02:00.00',
                                                              meeting_program_key: '1-S4X50SL-M100-M', phase_file_path: source_path,
                                                              team_id: team.id, team_key: team.editable_name)
      GogglesDb::DataImportMeetingRelaySwimmer.create!(import_key: "#{relay.import_key}-swimmer1", parent_import_key: relay.import_key,
                                                       phase_file_path: source_path, swimmer_id: shared_swimmer.id,
                                                       swimmer_key: andrea_key, relay_order: 1)
    end

    it 'updates only the rows of the saved swimmer' do
      expect(cascade_matteo_as_new!).to eq(2)
      expect([matteo_50sl.reload.swimmer_id, matteo_200mi.reload.swimmer_id]).to eq([nil, nil])
    end

    it "leaves the other swimmer's results, import keys, laps and relay legs untouched" do
      cascade_matteo_as_new!

      [andrea_50sl, andrea_50ra].each do |row|
        row.reload
        expect([row.swimmer_key, row.swimmer_id]).to eq([andrea_key, shared_swimmer.id])
        expect(row.import_key).to end_with("/#{andrea_key}")
      end
      expect(andrea_lap.reload.parent_import_key).to eq(andrea_50ra.import_key)
      expect([andrea_relay_leg.reload.swimmer_key, andrea_relay_leg.swimmer_id]).to eq([andrea_key, shared_swimmer.id])
    end

    it 'matches the other swimmer when its key is only a partial (gender-less) form of a Phase 3 key' do
      andrea_partial = create_mir('1-100SL-M25-M', '|DODARO|ANDREA|2002|asd Anzianotti Nuoto', shared_swimmer.id)

      cascade_matteo_as_new!
      expect(andrea_partial.reload.swimmer_id).to eq(shared_swimmer.id)
    end
  end

  context 'when a staged row is linked to the saved swimmer only by its id' do
    it 'still updates a row without a swimmer key' do
      keyless = create_mir('1-50SL-M25-M', nil, shared_swimmer.id)

      expect(cascade_matteo_as_new!).to eq(1)
      expect(keyless.reload.swimmer_id).to be_nil
    end

    it 'still updates a row whose key belongs to no Phase 3 swimmer' do
      drifted = create_mir('1-50SL-M25-M', 'M|DODARO|MATTEO|2002|Old team name', shared_swimmer.id)

      expect(cascade_matteo_as_new!).to eq(1)
      expect(drifted.reload.swimmer_id).to be_nil
    end
  end
end
