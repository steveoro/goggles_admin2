# frozen_string_literal: true

require 'rails_helper'

# Import::Solvers::SwimmerSolver with Import::Solvers::MeetingRoster (names cut by the source, gender-less rows).
RSpec.describe Import::Solvers::SwimmerSolver do
  let(:season) { GogglesDb::Season.find(242) }
  let(:category_type) { GogglesDb::CategoryType.where(season_id: season.id).first }
  let(:program) { FactoryBot.create(:meeting_program_individual) }
  let(:meeting_id) { program.meeting_event.meeting_session.meeting_id }
  let(:team) { FactoryBot.create(:team) }
  let(:team_key) { "PDF TEAM #{token}" }
  let(:token) { SecureRandom.alphanumeric(6).upcase.tr('0-9', 'A-J') }

  def swimmer!(last_name, first_name, year: 1980, gender: 'M', complete_name: nil)
    FactoryBot.create(:swimmer, last_name:, first_name:, complete_name: complete_name || "#{last_name} #{first_name}",
                                year_of_birth: year, gender_type: GogglesDb::GenderType.find_by(code: gender))
  end

  def badge!(swimmer, on_team = team)
    affiliation = GogglesDb::TeamAffiliation.find_by(team_id: on_team.id, season_id: season.id) ||
                  FactoryBot.create(:team_affiliation, team: on_team, season:)
    FactoryBot.create(:badge, swimmer:, category_type:, team_affiliation: affiliation, season:, team: on_team)
  end

  def result!(swimmer)
    badge = badge!(swimmer)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer:, team:, badge:, team_affiliation: badge.team_affiliation)
  end

  # Builds phase 3 from an LT4 'swimmers' dictionary shaped as a PDF extraction (+swimmers+: key => details) and
  # returns its data ('swimmers', 'badges').
  def build_phase3(swimmers, meeting: meeting_id, teams: [{ 'key' => team_key, 'team_id' => team.id }])
    Dir.mktmpdir do |tmp|
      src = File.join(tmp, 'meeting-lt4.json')
      File.write(src, JSON.generate('layoutType' => 4, 'swimmers' => swimmers))
      phase1 = File.join(tmp, 'meeting-lt4-phase1.json')
      File.write(phase1, JSON.generate('_meta' => {}, 'data' => { 'id' => meeting, 'header_date' => '2025-10-15' }))
      phase2 = File.join(tmp, 'meeting-lt4-phase2.json')
      File.write(phase2, JSON.generate('_meta' => {}, 'data' => { 'teams' => teams }))
      described_class.new(season:).build!(source_path: src, lt_format: 4, phase1_path: phase1, phase2_path: phase2)
      JSON.parse(File.read(File.join(tmp, 'meeting-lt4-phase3.json')))['data']
    end
  end

  def printed(last_name, first_name, gender: nil, year: 1980)
    { "#{gender}|#{last_name}|#{first_name}|#{year}|#{team_key}" =>
      { 'lastName' => last_name, 'firstName' => first_name, 'gender' => gender, 'year' => year, 'team' => team_key }.compact }
  end

  context 'with a name cut by the source and no printed gender, same year and team in the meeting' do
    let!(:full) { swimmer!("MONDINELLI#{token}", 'ALESSANDRO', gender: 'M') }
    let(:data) { build_phase3(printed("MONDINELLI#{token}", 'ALESSAND')) }
    let(:entry) { data['swimmers'].first }

    before(:each) { result!(full) }

    it 'binds the swimmer of the meeting with its complete name and gender, not as a guess' do
      expect(entry).to include('swimmer_id' => full.id, 'complete_name' => "MONDINELLI#{token} ALESSANDRO",
                               'last_name' => "MONDINELLI#{token}", 'first_name' => 'ALESSANDRO', 'gender_type_code' => 'M',
                               'match_kind' => 'meeting_roster', 'roster_net' => 'meeting', 'name_cut_in_source' => true,
                               'source_name' => "MONDINELLI#{token} ALESSAND", 'match_percentage' => 100.0, 'gender_guessed' => false)
      expect(entry['category_type_id']).to be_present
      expect(DataFix::ReviewRules.swimmer_needs_review?(entry)).to be(false)
    end

    it 'keeps the printed name in the key (gender added) and binds the badge to the same swimmer' do
      key = "M|MONDINELLI#{token}|ALESSAND|1980|#{team_key}"
      expect(entry['key']).to eq(key)
      expect(data['badges']).to contain_exactly(include('swimmer_key' => key, 'swimmer_id' => full.id, 'team_id' => team.id))
    end
  end

  it 'sends two roster candidates to review, unassigned, listed first among the matches' do
    first = swimmer!("CARPANI#{token}", 'FEDERICA MARIA GIULIA', gender: 'F')
    second = swimmer!("CARPANI#{token}", 'FEDERICA MARIA GRAZIA', gender: 'F')
    result!(first)
    result!(second)

    entry = build_phase3(printed("CARPANI#{token}", 'FEDERICA MARIA G', gender: 'F'))['swimmers'].first

    expect(entry['swimmer_id']).to be_nil
    expect(entry['roster_conflict']).to eq('several')
    expect(entry['fuzzy_matches'].first(2).pluck('id')).to contain_exactly(first.id, second.id)
    expect(entry['fuzzy_matches'].first(2)).to all(include('from_meeting_roster' => true))
    expect(DataFix::ReviewRules.swimmer_needs_review?(entry)).to be(true)
  end

  it 'sends a gender conflict to review, unassigned' do
    full = swimmer!("DEVOS#{token}", 'SOPHIE GILBERTE GREGOIRE', gender: 'M')
    result!(full)

    entry = build_phase3(printed("DEVOS#{token}", 'SOPHIE GILBERTE GR', gender: 'F'))['swimmers'].first

    expect(entry['swimmer_id']).to be_nil
    expect(entry['roster_conflict']).to eq('gender')
    expect(entry['fuzzy_matches'].first['id']).to eq(full.id)
    expect(DataFix::ReviewRules.swimmer_needs_review?(entry)).to be(true)
  end

  it 'does not bind a short printed name that is only the start of a longer one' do
    short_last = "R#{token[0, 4]}"
    result!(swimmer!(short_last, 'MARIANGELA', gender: 'F'))

    entry = build_phase3(printed(short_last, 'MARIA', gender: 'F'))['swimmers'].first

    expect(entry['match_kind']).to be_nil
    expect(entry['name_cut_in_source']).to be_nil
  end

  it 'binds by the season badges of the row team when the meeting is not in the DB' do
    full = swimmer!("FACCHINELLI#{token}", 'KAMINSKI DANIEL')
    badge!(full)

    entry = build_phase3(printed("FACCHINELLI#{token}", 'KAMINSKI', gender: 'M'), meeting: nil)['swimmers'].first

    expect(entry).to include('swimmer_id' => full.id, 'complete_name' => "FACCHINELLI#{token} KAMINSKI DANIEL",
                             'match_kind' => 'meeting_roster', 'roster_net' => 'team', 'name_cut_in_source' => true)
  end

  it 'takes the gender of a gender-less row from the team-matching candidate (team priority of the gendered path)' do
    short_last = "U#{token[0, 4]}" # ("UABCD ANNA" / "UABCD ANNAMARIA": a short prefix in a word, so no roster hit)
    other_team = FactoryBot.create(:team)
    namesake = swimmer!(short_last, 'ANNA', gender: 'F')
    badge!(namesake, other_team)
    teammate = swimmer!(short_last, 'ANNAMARIA', gender: 'F')
    badge!(teammate)
    teams = [{ 'key' => team_key, 'team_id' => team.id }, { 'key' => "OTHER #{token}", 'team_id' => other_team.id }]

    entry = build_phase3(printed(short_last, 'ANNA'), meeting: nil, teams:)['swimmers'].first

    expect(entry).to include('swimmer_id' => teammate.id, 'gender_type_code' => 'F', 'gender_guessed' => true, 'match_percentage' => 89.9)
    expect(entry['match_kind']).to be_nil
  end
end
