# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Maintenance::Operations::RanksRecompute do
  let(:meeting) { FactoryBot.create(:meeting) }

  it 'plans the Recompute::Ranks SQL of a meeting without writing' do
    program = health_individual_program(meeting)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 40, hundredths: 0, rank: 1)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 30, hundredths: 0, rank: 2)
    operation = described_class.new(meeting_id: meeting.id)
    plan = nil
    expect(primary_db_statements { plan = operation.plan }.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
    expect(plan.sql_lines).to eq(Recompute::Ranks.new(meeting: GogglesDb::Meeting.find(meeting.id)).call.sql_log)
    expect(plan.summary).to include('updates' => 2, 'updates_by_meeting' => { meeting.id.to_s => 2 })
    expect(plan).to have_attributes(season_id: meeting.season_id, health_group: 'results')
    expect(operation.file_base).to eq("recompute_ranks-meeting_#{meeting.id}")
    expect(operation.to_params).to eq('meeting_id' => meeting.id)
  end

  # One program of +target+ with a result per [seconds, rank].
  def add_results(target, *seconds_and_ranks)
    program = health_individual_program(target)
    seconds_and_ranks.each do |seconds, rank|
      FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:)
    end
  end

  it 'sums up a season: every meeting counted, only the meetings with changes listed, largest first', :aggregate_failures do
    second = FactoryBot.create(:meeting, season: meeting.season)
    third = FactoryBot.create(:meeting, season: meeting.season)
    add_results(meeting, [30, 1], [31, 2])
    add_results(second, [30, 2], [31, 2])
    add_results(third, [30, 2], [31, 1])
    summary = described_class.new(season_id: meeting.season_id).plan.summary
    expect(summary).to include('season_id' => meeting.season_id, 'meetings' => 3, 'updates' => 3)
    expect(summary['updates_by_meeting'].to_a).to eq([[third.id.to_s, 2], [second.id.to_s, 1]])
  end

  it 'plans nothing to apply when every rank is right', :aggregate_failures do
    add_results(meeting, [30, 1], [30, 1], [31, 3])
    plan = described_class.new(meeting_id: meeting.id).plan
    expect(plan).to be_empty
    expect(plan.write_statements_count).to eq(0)
    expect(plan.summary).to include('meetings' => 1, 'updates' => 0, 'updates_by_meeting' => {})
  end

  it 'targets a whole season with season_id (never derived from the meeting)' do
    operation = described_class.new(season_id: meeting.season_id)
    expect(operation.file_base).to eq("recompute_ranks-season_#{meeting.season_id}")
    expect(operation.subject).to eq(['season', meeting.season_id])
    expect(described_class.new(meeting_id: meeting.id).subject).to eq(['meeting', meeting.id])
  end

  it 'gives errors without raising for invalid params' do
    expect(described_class.new.plan.errors).to eq([I18n.t('maintenance.operations.ranks_recompute.errors.no_target')])
    expect(described_class.new(meeting_id: 0).plan.errors).to eq([I18n.t('maintenance.errors.not_found', what: 'Meeting', id: 0)])
  end

  it 'fixes the results.ranks finding, prefilled with the meeting of the finding (payload, else subject)' do
    expect(described_class.fixes).to eq(['results.ranks'])
    with_payload = FactoryBot.build(:ops_health_finding, check_key: 'results.ranks', subject_id: 5, payload: { 'meeting_id' => 7 })
    without = FactoryBot.build(:ops_health_finding, check_key: 'results.ranks', subject_id: 5, payload: {})
    expect(described_class.params_from_finding(with_payload)).to eq('meeting_id' => 7)
    expect(described_class.params_from_finding(without)).to eq('meeting_id' => 5)
    expect(described_class.offer_for?(without)).to be(true)
    expect(described_class.offer_for?(FactoryBot.build(:ops_health_finding, check_key: 'results.duplicates'))).to be(false)
  end

  describe 'on a FINA or LEN season (official places: re-ranking only by hand, with a typed confirmation)' do
    def international_meeting(code)
      FactoryBot.create(:meeting, season: FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code:)))
    end

    it 'asks for RERANK FINA <season id> on a FINA season, with the warning', :aggregate_failures do
      target = international_meeting('MASFINA')
      add_results(target, [30, 3], [31, 12])
      operation = described_class.new(season_id: target.season_id)
      plan = operation.plan
      expect(operation.confirmation_for(plan)).to eq(:typed)
      expect(operation.typed_token).to eq("RERANK FINA #{target.season_id}")
      expect(plan.summary).to include('international' => 'FINA')
      expect(plan.warnings).to include(I18n.t('maintenance.operations.ranks_recompute.warnings.international', federation: 'FINA'))
    end

    it 'asks for RERANK LEN <meeting id> on a meeting of a LEN season' do
      target = international_meeting('MASLEN')
      add_results(target, [30, 2])
      operation = described_class.new(meeting_id: target.id)
      expect(operation.confirmation_for(operation.plan)).to eq(:typed)
      expect(operation.typed_token).to eq("RERANK LEN #{target.id}")
    end

    it 'stays one click on a FIN season, without the international key nor the warning', :aggregate_failures do
      add_results(meeting, [30, 2])
      operation = described_class.new(meeting_id: meeting.id)
      plan = operation.plan
      expect(operation.confirmation_for(plan)).to eq(:one_click)
      expect(operation.typed_token).to be_nil
      expect(plan.summary).not_to have_key('international')
      expect(plan.warnings).to be_empty
    end
  end
end
