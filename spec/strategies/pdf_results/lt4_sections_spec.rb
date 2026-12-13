# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Lt4Sections do
  let(:swimmer_key) { "M|#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name.upcase}|1980|Nuoto Club" }
  let(:lt4) do
    {
      'layoutType' => 4, 'meetingName' => 'Trofeo Sezioni', 'dates' => '2026-11-01', 'seasonId' => 262,
      'swimmers' => { swimmer_key => { 'gender' => 'M', 'year' => 1980 } },
      'teams' => { 'Nuoto Club' => { 'name' => 'Nuoto Club' } },
      'teamRankings' => [{ 'pos' => '1', 'team' => 'Nuoto Club', 'overall_score' => '120' }],
      'events' => [{ 'eventCode' => '100SL', 'eventGender' => 'M', 'sessionOrder' => 1, 'relay' => false,
                     'results' => [{ 'swimmer' => swimmer_key, 'team' => 'Nuoto Club', 'timing' => '1:02.30', 'ranking' => '1' }] }],
      '_meta' => { 'source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => 2, 'warnings' => [] }
    }
  end

  def changed(&)
    described_class.changed_phases(lt4, lt4.deep_dup.tap(&))
  end

  it 'digests every phase section' do
    expect(described_class.digests(lt4).keys).to eq([1, 2, 3, 4, 5])
  end

  it 'finds nothing changed between equal files' do
    expect(described_class.changed_phases(lt4, lt4.deep_dup)).to eq([])
  end

  it 'ignores a change of the extraction notes only' do
    expect(changed { |new| new['_meta'].merge!('profile_version' => 3, 'warnings' => ['p.2: column moved']) }).to eq([])
  end

  it 'reports a team name as a change of the teams and of the results' do
    expect(changed { |new| new['teams']['Nuoto Club']['name'] = 'Nuoto Club ASD' }).to eq([2, 5])
  end

  it 'reports a team ranking as a change of the teams and of the results' do
    expect(changed { |new| new['teamRankings'].first['overall_score'] = '118' }).to eq([2, 5])
  end

  it 'reports a swimmer as a change of the swimmers and of the results' do
    expect(changed { |new| new['swimmers'][swimmer_key]['year'] = 1981 }).to eq([3, 5])
  end

  it 'reports a result time as a change of the results only' do
    expect(changed { |new| new['events'].first['results'].first['timing'] = '1:02.40' }).to eq([5])
  end

  it 'reports an event field as a change of the events and of the results' do
    expect(changed { |new| new['events'].first['sessionOrder'] = 2 }).to eq([4, 5])
  end

  it 'reports a meeting date as a change of the header and of the results' do
    expect(changed { |new| new['dates'] = '2026-11-02' }).to eq([1, 5])
  end

  it 'counts an unreadable old file as changed everywhere' do
    expect(described_class.changed_phases(nil, lt4)).to eq([1, 2, 3, 4, 5])
  end
end
