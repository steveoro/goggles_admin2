# frozen_string_literal: true

# = DbComparisonFixture
#
# A small meeting in the test DB (factories) for the PdfResults::DbComparison specs: include it explicitly with
# DbComparisonLt4 (the LT4 Hash of a PDF agreeing with it on every compared field; an example changes the LT4 to
# produce the difference it checks).
#
# DB rows (team ALFA unless said otherwise):
# - 100SL M: ROSSI MARIO 1980 M45 (rank 1, 1'02.30, lap 50m 30.00), BIANCHI LUCA 1979 M45 (2, 1'03.00),
#   MARANGONI ALESSANDRO GIOVANNI 1970 BETA M50 (1, 1'05.00; the PDF cuts the name), NERI PAOLO 1985 M40 (no time,
#   disqualified, rank 0);
# - 100SL F: VERDI ANNA 1981 M45 (1, 1'10.00) and VERDI ANNA MARIA 1981, team BETA, filed in M40 (1, 1'15.00); the PDF
#   prints "VERDI ANNA" for both (the DB keeps homonyms apart by their complete name: unique with the year);
# - 200SL M: GIALLI LUCA 1990 M40 (1, 2'08.00, laps 50m 30.00, 100m 1'02.00, 150m 1'35.00);
# - S4X50SL M 160-199: relay ALFA (1, 2'00.00), legs ROSSI 30.00, BIANCHI 31.00, NERI 29.50, GIALLI 29.50.
module DbComparisonFixture
  # Builds the DB meeting; returns { meeting:, mirs: { key => MIR }, mrr:, laps: { key => [Lap] } }.
  def build_comparison_meeting
    @fixture = { meeting: FactoryBot.create(:meeting), mirs: {}, laps: {} }
    @fixture[:session] = FactoryBot.create(:meeting_session, meeting: @fixture[:meeting])
    build_teams_and_swimmers
    build_individual_results
    build_relay
    @fixture
  end

  private

  def build_teams_and_swimmers
    season = @fixture[:meeting].season
    @teams = %w[ALFA BETA].to_h do |suffix|
      team = FactoryBot.create(:team, name: "NUOTO CLUB #{suffix}", editable_name: "NUOTO CLUB #{suffix}")
      [suffix, { team:, affiliation: FactoryBot.create(:team_affiliation, team:, season:) }]
    end
    @swimmers = DbComparisonLt4::SWIMMERS.to_h do |key, (last, first, year, gender)|
      [key, FactoryBot.create(:swimmer, last_name: last, first_name: first, complete_name: "#{last} #{first}", year_of_birth: year,
                                        gender_type: GogglesDb::GenderType.send(gender))]
    end
    @categories = { 'M40' => 40, 'M45' => 45, 'M50' => 50, '160-199' => 160 }.to_h do |code, age|
      [code, FactoryBot.create(:category_type, season:, code:, age_begin: age, age_end: age + (age > 100 ? 39 : 4), relay: age > 100)]
    end
  end

  def build_individual_results
    {
      ['100SL', :male, 'M45'] => [[:rossi, 1, 6230], [:bianchi, 2, 6300]], ['100SL', :male, 'M50'] => [[:marangoni, 1, 6500]],
      ['100SL', :male, 'M40'] => [[:neri, 0, 0]], ['100SL', :female, 'M45'] => [[:verdi_alfa, 1, 7000]],
      ['100SL', :female, 'M40'] => [[:verdi_beta, 1, 7500, 'BETA']], ['200SL', :male, 'M40'] => [[:gialli, 1, 12_800]]
    }.each do |(code, gender, category), rows|
      program = program_for(code, gender, category)
      rows.each { |key, rank, time, team| @fixture[:mirs][key] = create_mir(program, key, rank, time, team || (key == :marangoni ? 'BETA' : 'ALFA')) }
    end
    add_laps(:rossi, 50 => 3000)
    add_laps(:gialli, 50 => 3000, 100 => 6200, 150 => 9500)
  end

  def build_relay
    team = @teams['ALFA']
    @fixture[:mrr] = FactoryBot.create(:meeting_relay_result, meeting_program: program_for('S4X50SL', :male, '160-199'), team: team[:team],
                                                              team_affiliation: team[:affiliation], rank: 1, **timing(12_000), standard_points: 0,
                                                              meeting_points: 0, relay_code: '', disqualified: false)
    [[:rossi, 3000], [:bianchi, 3100], [:neri, 2950], [:gialli, 2950]].each_with_index do |(key, time), idx|
      badge = FactoryBot.create(:badge, swimmer: @swimmers[key], team_affiliation: team[:affiliation], season: @fixture[:meeting].season,
                                        team: team[:team], category_type: @categories['M45'])
      FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: @fixture[:mrr], swimmer: @swimmers[key], badge:, relay_order: idx + 1,
                                                **timing(time), stroke_type: GogglesDb::StrokeType.find(GogglesDb::StrokeType::FREESTYLE_ID))
    end
  end

  def program_for(code, gender, category)
    @events ||= {}
    event = (@events[code] ||= FactoryBot.create(:meeting_event, meeting_session: @fixture[:session], event_type: GogglesDb::EventType.find_by!(code:)))
    FactoryBot.create(:meeting_program, meeting_event: event, category_type: @categories.fetch(category), gender_type: GogglesDb::GenderType.send(gender))
  end

  def create_mir(program, key, rank, time, team_suffix)
    team = @teams.fetch(team_suffix)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, swimmer: @swimmers[key], team: team[:team], team_affiliation: team[:affiliation],
                                                  badge: nil, rank:, **timing(time), disqualified: time.zero?, standard_points: 0, meeting_points: 0,
                                                  disqualification_code_type: nil, out_of_race: false)
  end

  def add_laps(key, cumulatives)
    mir = @fixture[:mirs][key]
    @fixture[:laps][key] = cumulatives.map do |length, cum|
      start = timing(cum).transform_keys { |unit| :"#{unit}_from_start" }
      FactoryBot.create(:lap, meeting_individual_result: mir, meeting_program: mir.meeting_program, swimmer: mir.swimmer, team: mir.team,
                              length_in_meters: length, **timing(cum), **start)
    end
  end

  def timing(hundredths)
    minutes, rest = hundredths.divmod(6000)
    { minutes:, seconds: rest / 100, hundredths: rest % 100 }
  end
end
