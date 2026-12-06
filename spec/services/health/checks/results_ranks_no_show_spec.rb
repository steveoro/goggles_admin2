# frozen_string_literal: true

require 'rails_helper'

# 'results.ranks' and the no-show rule (Import::ResultOutcome): a no-show stored without the DSQ flag, with no time,
# rank 0 and its printed marker as the note, is not valid for ranking and holds the rank it must hold: no finding.
RSpec.describe 'Health::Checks::Results: results.ranks with stored no-shows' do # rubocop:disable RSpec/DescribeClass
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

  it 'is clean with unflagged no-shows of rank 0 next to ranked results' do
    mir(30, 1)
    mir(31, 2)
    mir(0, 0, disqualification_notes: 'NP')
    mir(0, 0, disqualification_notes: 'Assente')
    mir(0, 0)
    expect(findings).to be_empty
  end

  it 'still reports an unflagged no-show that holds a rank' do
    mir(30, 1)
    mir(0, 2, disqualification_notes: 'NP')
    expect(findings.first.payload).to include('invalid_with_rank' => 1)
  end
end
