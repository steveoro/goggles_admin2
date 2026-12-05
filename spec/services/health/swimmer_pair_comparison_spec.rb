# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Health::SwimmerPairComparison do
  let(:male) { GogglesDb::GenderType.male }
  let(:city) { FactoryBot.create(:city, name: 'ZZ Bergamo') }
  let(:team) { FactoryBot.create(:team, editable_name: 'ZZ Alpha Aquatics', city:) }
  let(:other_team) { FactoryBot.create(:team, editable_name: 'ZZ Beta Nuoto') }
  # (far in the future: always among the latest FIN seasons of the test DB)
  let(:newest) { fin_season(2402) }
  let(:previous) { fin_season(2401) }
  let(:first) { swimmer(1970) }
  let(:second) { swimmer(1971) }
  let(:pair) { [first.id, second.id].sort }

  def fin_season(year)
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID, begin_date: Date.new(year, 10, 1),
                               end_date: Date.new(year + 1, 9, 30))
  end

  def swimmer(year)
    FactoryBot.create(:swimmer, last_name: 'ZZPLUTARCO', first_name: 'ANSELMO', complete_name: 'ZZPLUTARCO ANSELMO',
                                year_of_birth: year, gender_type: male)
  end

  def badge(swimmer, season, on_team = team)
    affiliation = GogglesDb::TeamAffiliation.find_by(season:, team: on_team) || FactoryBot.create(:team_affiliation, season:, team: on_team)
    category = GogglesDb::CategoryType.find_by(season:) || FactoryBot.create(:category_type, season:)
    FactoryBot.create(:badge, season:, swimmer:, team: on_team, team_affiliation: affiliation, category_type: category)
  end

  def program(season)
    health_individual_program(FactoryBot.create(:meeting, season:))
  end

  def result(badge, program, seconds)
    FactoryBot.create(:meeting_individual_result, badge:, swimmer: badge.swimmer, team: badge.team, team_affiliation: badge.team_affiliation,
                                                  meeting_program: program, minutes: 0, seconds:, hundredths: 0)
  end

  def compare(season_id: newest.id) = described_class.for_pair(second.id, first.id, season_id:)

  it 'lists the seasons with a badge, newest first, with teams, cities and result counts, and reads same team as same_person' do
    badge_a = badge(first, newest)
    badge(first, previous, other_team)
    badge_b = badge(second, newest)
    2.times { result(badge_a, program(newest), 30) }
    result(badge_b, program(newest), 31)

    comparison = compare
    expect(comparison.swimmers.map(&:id)).to eq(pair)
    expect(comparison.rows.map { |row| row.season.id }).to eq([newest.id, previous.id])
    row = comparison.rows.first
    expect(row.relation).to eq(:same_team)
    expect(row.shared_meetings).to eq(0)
    expect(row.badges.map { |list| list.map { |info| [info.team_name, info.city, info.results] } })
      .to eq([[['ZZ Alpha Aquatics', 'ZZ Bergamo', 2]], [['ZZ Alpha Aquatics', 'ZZ Bergamo', 1]]])
    expect(comparison.rows.last.relation).to eq(:one_only)
    expect(comparison.verdict).to eq('same_person')
    expect(comparison.verdict_seasons.map(&:id)).to eq([newest.id])
  end

  it 'reads the same race with different times as different_people, and with the same times as same_results' do
    shared = program(newest)
    result(badge(first, newest), shared, 30)
    result(badge(second, newest, other_team), shared, 35)
    comparison = compare
    expect(comparison.rows.first).to have_attributes(shared_meetings: 1, clashes: 1, same_time_clashes: 0)
    expect(comparison.verdict).to eq('different_people')

    GogglesDb::MeetingIndividualResult.unscoped.where(swimmer_id: second.id).find_each { |mir| mir.update!(seconds: 30) }
    expect(compare).to have_attributes(verdict: 'same_results')
  end

  it 'reads different teams in a season as different_teams, a common team in other seasons only as same_team_other_seasons' do
    badge(first, newest)
    badge(second, newest, other_team)
    expect(compare.verdict).to eq('different_teams')

    GogglesDb::Badge.unscoped.where(swimmer_id: second.id).delete_all
    badge(second, previous)
    expect(compare).to have_attributes(verdict: 'same_team_other_seasons')
    expect(compare.verdict_seasons.map(&:id)).to eq([newest.id, previous.id])

    GogglesDb::Badge.unscoped.where(swimmer_id: second.id).delete_all
    expect(compare.verdict).to eq('unclear')
  end

  it 'compares the WINDOW latest FIN seasons, the finding season and the older FIN seasons where both hold a badge' do
    latest = Array.new(described_class::WINDOW) { |index| fin_season(2410 + index) }
    old_shared = fin_season(1990)
    old_single = fin_season(1991)
    csi = FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_CSI_ID, begin_date: Date.new(1992, 10, 1),
                                     end_date: Date.new(1993, 9, 30))
    [old_shared, csi].each { |season| [first, second].each { |swimmer| badge(swimmer, season) } }
    badge(first, old_single)
    badge(first, latest.last)

    window = described_class.window(csi.id)
    expect(window.fin_seasons.map(&:id)).to eq(latest.reverse.map(&:id))
    expect(window.extra_season.id).to eq(csi.id)
    expect(described_class.window(latest.first.id).extra_season).to be_nil

    comparison = compare(season_id: csi.id)
    expect(comparison.rows.map { |row| row.season.id }).to eq([latest.last.id, csi.id, old_shared.id])
    expect(comparison.older?(comparison.rows.last)).to be(true)
    expect(comparison.older?(comparison.rows[1])).to be(false)
    expect(comparison.verdict).to eq('same_person')
  end

  it 'batches several pairs and leaves out a pair whose swimmer no longer exists' do
    third = swimmer(1972)
    badge(first, newest)
    results = described_class.for_pairs([[second.id, first.id], [third.id, 0]], season_id: newest.id)
    expect(results.keys).to eq([pair])
    expect(described_class.for_pair(first.id, 0, season_id: newest.id)).to be_nil
    expect(described_class.for_pairs([], season_id: newest.id)).to eq({})
  end
end
