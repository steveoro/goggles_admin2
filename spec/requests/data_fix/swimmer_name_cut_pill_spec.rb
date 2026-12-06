# frozen_string_literal: true

require 'rails_helper'

# Step 3 card of a swimmer bound by Import::Solvers::MeetingRoster to a name printed cut short by the source.
RSpec.describe 'DataFix Step 3 name-cut pill' do
  include AdminSignInHelpers

  let(:temp_dir) { Dir.mktmpdir }
  let(:source_file) { File.join(temp_dir, 'test_source.json') }
  let(:season) { FactoryBot.create(:season) }
  let(:cut_swimmer) { FactoryBot.create(:swimmer, last_name: 'MONDINELLI', first_name: 'ALESSANDRO', complete_name: 'MONDINELLI ALESSANDRO') }
  let(:other_swimmer) { FactoryBot.create(:swimmer) }
  # (the operator may bind the card to another swimmer afterwards: the pill then goes)
  let(:bound_id) { cut_swimmer.id }

  before(:each) do
    sign_in_admin(prepare_admin_user)
    File.write(source_file, JSON.generate({ 'layoutType' => 4, 'swimmers' => {} }))
    roster_match = { 'id' => cut_swimmer.id, 'display_label' => '(This meeting) MONDINELLI ALESSANDRO', 'from_meeting_roster' => true,
                     'name_match' => 'prefix' }
    swimmers = [
      { 'key' => 'M|MONDINELLI|ALESSAND|1990|Team A', 'last_name' => 'MONDINELLI', 'first_name' => 'ALESSANDRO',
        'complete_name' => 'MONDINELLI ALESSANDRO', 'year_of_birth' => 1990, 'gender_type_code' => 'M', 'swimmer_id' => bound_id,
        'match_kind' => 'meeting_roster', 'roster_net' => 'meeting', 'name_cut_in_source' => true, 'source_name' => 'MONDINELLI ALESSAND',
        'match_percentage' => 100.0, 'fuzzy_matches' => [roster_match] },
      { 'key' => 'M|OTHER|SWIMMER|1985|Team A', 'last_name' => 'OTHER', 'first_name' => 'SWIMMER', 'complete_name' => 'OTHER SWIMMER',
        'year_of_birth' => 1985, 'gender_type_code' => 'M', 'swimmer_id' => other_swimmer.id, 'match_kind' => 'meeting_roster',
        'name_cut_in_source' => false, 'match_percentage' => 100.0, 'fuzzy_matches' => [] }
    ]
    PhaseFileManager.new(source_file.sub('.json', '-phase3.json'))
                    .write!(data: { 'season_id' => season.id, 'swimmers' => swimmers, 'badges' => [] }, meta: { 'generator' => 'test' })
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  it 'shows the pill, with the printed and the complete DB name, on the cut card only' do
    get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'none')

    expect(response).to be_successful
    page = response.parsed_body
    pills = page.css('.data-fix-name-cut-badge')
    expect(pills.size).to eq(1)
    expect(pills.first.text.squish).to eq(I18n.t('data_fix.wizard.badges.name_cut'))
    expect(pills.first['title']).to include('MONDINELLI ALESSAND', 'MONDINELLI ALESSANDRO')
    expect(pills.first.ancestors('.data-fix-card').first.text).to include('MONDINELLI ALESSANDRO')
  end

  context 'when the operator bound the card to another swimmer' do
    let(:bound_id) { other_swimmer.id }

    it 'shows no pill' do
      get review_swimmers_path(file_path: source_file, phase3_v2: 1, filter_state: 'none')

      expect(response.parsed_body.css('.data-fix-name-cut-badge')).to be_empty
    end
  end
end
