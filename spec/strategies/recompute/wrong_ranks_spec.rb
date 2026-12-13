# frozen_string_literal: true

require 'rails_helper'

# Recompute::WrongRanks expresses the one rank rule in SQL; these examples keep it equal to the Ruby rule
# (Recompute::CompetitionRanking, used by Phase 5) on the same rows.
RSpec.describe Recompute::WrongRanks do
  let(:meeting) { FactoryBot.create(:meeting) }
  let(:program) { health_individual_program(meeting) }

  def mir(seconds, rank, **attributes)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:, **attributes)
  end

  def wrong_rows
    described_class.call(season_id: meeting.season_id, meeting_id: meeting.id)
  end

  # The rank the SQL expects for +row+: the 'expected' of its wrong row, else its stored rank (already right).
  def expected_by_sql(row, found = wrong_rows)
    found.find { |wrong| wrong['id'] == row.id }&.fetch('expected') || row.rank
  end

  it 'gives the ranks of Recompute::CompetitionRanking: ties, DSQ timed or not, out of race, timeless' do
    rows = [mir(30, 3), mir(30, 1), mir(31, 1), mir(25, 1, disqualified: true), mir(0, 4, disqualified: true),
            mir(28, 2, out_of_race: true), mir(0, 0), mir(35, 9)]
    found = wrong_rows
    expect(rows.to_h { |row| [row.id, expected_by_sql(row, found)] })
      .to eq(Recompute::CompetitionRanking.for_rows(rows.map(&:reload)).transform_keys(&:id))
  end

  it 'counts a NULL time part or flag as 0, as Recompute::CompetitionRanking does' do
    rows = [mir(30, 2), mir(31, 1), mir(29, 3), mir(32, 4), mir(28, 0)]
    rows[0].update_columns(minutes: nil) # rubocop:disable Rails/SkipsModelValidations
    rows[1].update_columns(hundredths: nil) # rubocop:disable Rails/SkipsModelValidations
    rows[2].update_columns(disqualified: nil) # rubocop:disable Rails/SkipsModelValidations
    rows[3].update_columns(out_of_race: nil) # rubocop:disable Rails/SkipsModelValidations
    rows[4].update_columns(minutes: nil, seconds: nil, hundredths: nil) # rubocop:disable Rails/SkipsModelValidations
    found = wrong_rows
    expect(rows.to_h { |row| [row.id, expected_by_sql(row.reload, found)] })
      .to eq(Recompute::CompetitionRanking.for_rows(rows).transform_keys(&:id))
  end

  it 'returns a NULL rank as wrong, on a valid and on an invalid row' do
    valid = mir(30, 1).tap { |row| row.update_columns(rank: nil) } # rubocop:disable Rails/SkipsModelValidations
    dsq = mir(31, 1, disqualified: true).tap { |row| row.update_columns(rank: nil) } # rubocop:disable Rails/SkipsModelValidations
    found = wrong_rows.index_by { |row| row['id'] }
    expect(found.values_at(valid.id, dsq.id).map { |row| row.values_at('current_rank', 'expected') }).to eq([[nil, 1], [nil, 0]])
  end

  it 'checks relay results with the same rule, after the individual ones' do
    wrong_mir = mir(30, 2)
    relay = health_add_mrr(meeting)
    relay.update_columns(minutes: 2, seconds: 0, hundredths: 0, rank: 5, disqualified: false, out_of_race: false) # rubocop:disable Rails/SkipsModelValidations
    expect(wrong_rows.map { |row| row.values_at('type', 'id', 'expected') }).to eq([['mir', wrong_mir.id, 1], ['mrr', relay.id, 1]])
  end

  it 'returns the program, the stored rank and the time of each row', :aggregate_failures do
    row = FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 1, seconds: 2, hundredths: 3, rank: 4)
    found = wrong_rows.sole
    expect(found).to include('meeting_id' => meeting.id, 'id' => row.id, 'type' => 'mir', 'meeting_program_id' => program.id,
                             'current_rank' => 4, 'expected' => 1, 'minutes' => 1, 'seconds' => 2, 'hundredths' => 3)
    expect(described_class::TABLES).to eq('mir' => 'meeting_individual_results', 'mrr' => 'meeting_relay_results')
  end

  it 'limits the rows to the meeting when meeting_id is given, else takes the whole season' do
    other = FactoryBot.create(:meeting, season: meeting.season)
    first_wrong = mir(30, 2)
    other_wrong = FactoryBot.create(:meeting_individual_result, meeting_program: health_individual_program(other),
                                                                minutes: 0, seconds: 30, hundredths: 0, rank: 2)
    expect(wrong_rows.pluck('id')).to eq([first_wrong.id])
    expect(described_class.call(season_id: meeting.season_id).pluck('id')).to contain_exactly(first_wrong.id, other_wrong.id)
  end

  it 'returns nothing when every rank is right' do
    mir(30, 1)
    mir(31, 2)
    expect(wrong_rows).to eq([])
  end
end
