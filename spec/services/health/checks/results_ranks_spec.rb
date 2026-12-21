# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Health::Checks::Results: results.ranks' do # rubocop:disable RSpec/DescribeClass
  let(:season) { closed_health_season }
  let(:meeting) { FactoryBot.create(:meeting, season:) }
  let(:program) { health_individual_program(meeting) }
  let(:findings) do
    Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                           .select { |finding| finding.check_key == 'results.ranks' }
  end

  def mir(seconds, rank, **attributes)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:,
                                                  disqualified: false, out_of_race: false, **attributes)
  end

  it 'reports a disqualified result that has a rank (error)' do
    mir(30, 1)
    dsq = mir(35, 2, disqualified: true)
    expect(findings.size).to eq(1)
    expect(findings.first).to have_attributes(severity: 'error', subject_id: meeting.id)
    expect(findings.first.payload).to include('invalid_with_rank' => 1, 'wrong_rank_results' => 0)
    expect(findings.first.payload['invalid_ids']).to contain_exactly(include('type' => 'mir', 'id' => dsq.id, 'rank' => 2, 'expected' => 0))
    expect(findings.first.title_args).to include('invalid' => 1, 'wrong' => 0)
  end

  it 'reports out-of-race and timeless results with a rank' do
    mir(30, 1)
    mir(40, 2, out_of_race: true)
    mir(0, 3)
    expect(findings.first.payload).to include('invalid_with_rank' => 2)
  end

  it 'is clean when tied times share a rank and the next one is skipped, and invalid rows have rank 0' do
    mir(30, 1)
    mir(30, 1)
    mir(31, 3)
    mir(50, 0, disqualified: true)
    expect(findings).to be_empty
  end

  it 'reports tied times with distinct ranks, as a warning with the first ids' do
    a = mir(30, 1)
    b = mir(30, 2)
    mir(31, 3)
    expect(findings.size).to eq(1)
    expect(findings.first).to have_attributes(severity: 'warning')
    expect(findings.first.payload).to include('invalid_with_rank' => 0, 'wrong_rank_results' => 1, 'wrong_rank_programs' => 1,
                                              'program_ids' => [program.id])
    expect(findings.first.payload['wrong_ranks']).to contain_exactly(include('id' => b.id, 'rank' => 2, 'expected' => 1))
    expect(a.id).not_to eq(b.id)
  end

  it 'checks the relay results of a program too' do
    mrr_program = FactoryBot.create(:meeting_program_relay, meeting_event: FactoryBot.create(:meeting_event_relay, meeting_session: health_session(meeting)))
    FactoryBot.create(:meeting_relay_result, meeting_program: mrr_program, minutes: 1, seconds: 50, hundredths: 0, rank: 1, disqualified: false, out_of_race: false)
    dsq = FactoryBot.create(:meeting_relay_result, meeting_program: mrr_program, minutes: 2, seconds: 0, hundredths: 0, rank: 2, disqualified: true,
                                                   out_of_race: false)
    expect(findings.first.payload['invalid_ids']).to contain_exactly(include('type' => 'mrr', 'id' => dsq.id, 'expected' => 0))
  end

  it 'offers the ranks.recompute operation for the finding, prefilled with the meeting' do
    mir(30, 1, disqualified: true)
    stored = FactoryBot.build(:ops_health_finding, check_key: 'results.ranks', subject_id: meeting.id, payload: findings.first.payload)
    expect(Maintenance::Registry.for_finding(stored).map(&:key)).to eq(['ranks.recompute'])
  end

  describe 'on a FINA or LEN season (official places of every nation: gaps kept as they are)' do
    def international_season(code)
      FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:), begin_date: Date.current - 2.years,
                                 end_date: Date.current - 1.year)
    end

    it 'reports the gaps as info, kept as they are, and still offers the manual recompute', :aggregate_failures do
      season = international_season('MASFINA')
      program = health_individual_program(FactoryBot.create(:meeting, season:))
      [[30, 3], [31, 12]].each do |seconds, rank|
        FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:,
                                                      disqualified: false, out_of_race: false)
      end
      found = Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                                     .select { |finding| finding.check_key == 'results.ranks' }
      expect(found.size).to eq(1)
      expect(found.first).to have_attributes(severity: 'info', title_key: 'finding_international')
      expect(found.first.title).to include('FINA', 'kept as they are')
      expect(found.first.payload).to include('international' => 'FINA', 'wrong_rank_results' => 2)
      stored = FactoryBot.build(:ops_health_finding, check_key: 'results.ranks', severity: 'info', subject_id: program.meeting_event.meeting_session.meeting_id,
                                                     payload: found.first.payload)
      expect(Maintenance::Registry.for_finding(stored).map(&:key)).to eq(['ranks.recompute'])
    end

    it 'still reports a ranked disqualified result as an error, gaps included in the same finding', :aggregate_failures do
      season = international_season('MASLEN')
      program = health_individual_program(FactoryBot.create(:meeting, season:))
      [[30, 3, false], [31, 12, false], [35, 13, true]].each do |seconds, rank, disqualified|
        FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:,
                                                      disqualified:, out_of_race: false)
      end
      found = Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                                     .select { |finding| finding.check_key == 'results.ranks' }
      expect(found.size).to eq(1)
      expect(found.first).to have_attributes(severity: 'error', title_key: 'finding')
      expect(found.first.payload).to include('international' => 'LEN', 'invalid_with_rank' => 1, 'wrong_rank_results' => 2)
    end
  end
end
