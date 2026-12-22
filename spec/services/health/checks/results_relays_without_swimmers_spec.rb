# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Health::Checks::Results: results.relays_without_swimmers' do # rubocop:disable RSpec/DescribeClass
  let(:season) { closed_health_season }
  let(:meeting) { FactoryBot.create(:meeting, season:) }

  def findings
    Health::Checks::Results.new(season:, entry: health_entry(season, status: :closed)).call
                           .select { |finding| finding.check_key == 'results.relays_without_swimmers' }
  end

  def zero_counter(mrr)
    mrr.update_columns(meeting_relay_swimmers_count: 0) # rubocop:disable Rails/SkipsModelValidations
  end

  it 'reports the relays with a zero counter and no swimmer rows, one finding per meeting' do
    first = health_add_mrr(meeting)
    second = health_add_mrr(meeting)
    [first, second].each { |mrr| zero_counter(mrr) }
    expect(findings.size).to eq(1)
    expect(findings.first).to have_attributes(severity: 'warning', subject_id: meeting.id)
    expect(findings.first.title_args).to include('count' => 2)
    expect(findings.first.payload).to include('relays' => 2, 'relay_ids' => [first.id, second.id], 'counter_mismatches' => 0)
  end

  it 'reports nothing for a relay with swimmers' do
    mrr = health_add_mrr(meeting)
    FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr)
    expect(mrr.reload.meeting_relay_swimmers_count).to be_positive
    expect(findings).to be_empty
  end

  # (0.20.54) A relay that did not start has no swimmers by nature: no time and a no-show note ("NP", "Assente").
  it 'leaves out a timeless relay whose note says it did not start, never one with a time or another note', :aggregate_failures do
    no_show = health_add_mrr(meeting)
    no_show.update_columns(minutes: 0, seconds: 0, hundredths: 0, rank: 0, disqualified: false, disqualification_notes: 'NP') # rubocop:disable Rails/SkipsModelValidations
    timed = health_add_mrr(meeting)
    timed.update_columns(minutes: 3, seconds: 18, hundredths: 60, rank: 0, disqualification_notes: 'NP') # rubocop:disable Rails/SkipsModelValidations
    retired = health_add_mrr(meeting)
    retired.update_columns(minutes: 0, seconds: 0, hundredths: 0, disqualification_notes: 'RT') # rubocop:disable Rails/SkipsModelValidations
    [no_show, timed, retired].each { |mrr| zero_counter(mrr) }
    expect(findings.first.payload).to include('relays' => 2, 'relay_ids' => [timed.id, retired.id], 'counter_mismatches' => 0)
  end

  it 'counts apart a relay whose counter and rows disagree, without making a finding by itself' do
    mrr = health_add_mrr(meeting)
    FactoryBot.create(:meeting_relay_swimmer, meeting_relay_result: mrr)
    zero_counter(mrr) # rows but counter 0
    expect(findings).to be_empty
    empty = health_add_mrr(meeting)
    zero_counter(empty)
    expect(findings.first.payload).to include('relays' => 1, 'relay_ids' => [empty.id], 'counter_mismatches' => 1, 'counter_mismatch_ids' => [mrr.id])
  end
end
