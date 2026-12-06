# frozen_string_literal: true

require 'rails_helper'

# The review reasons of a pair across genders, sessions or outcomes (0.10.121).
RSpec.describe DataFix::OverwriteReviewClassifier do
  subject(:classifier) { described_class.new(season_id: 262) }

  let(:relation) { instance_double(ActiveRecord::Relation) }

  before(:each) do
    allow(GogglesDb::CategoryType).to receive(:where).and_return(relation)
    allow(relation).to receive(:order).and_return(relation)
    allow(relation).to receive(:pluck).with(:code).and_return(%w[M25 M30])
  end

  def candidate(target_key: '1-50SL-M25-M', **extra)
    { 'category_code' => 'M25', 'gender_code' => 'M', 'session_order' => 1, 'minutes' => 0, 'seconds' => 36, 'hundredths' => 5,
      'disqualified' => false, 'merge_target_import_key' => 'import-target', 'merge_target_program_key' => target_key,
      'merge_target_disqualified' => false, 'merge_target_timeless' => false, 'timing_delta_hundredths' => 0,
      'target_state' => 'target_unbound', 'merge_ambiguous' => false, 'correct_result_count' => 0, 'target_prebound' => false }
      .merge(extra.transform_keys(&:to_s))
  end

  def reasons(row) = classifier.call(row)['review_reasons']

  it 'lists nothing for a pair in the same gender, session and outcome' do
    expect(reasons(candidate)).to be_empty
  end

  it "lists a pair across genders as 'gender_change'", :aggregate_failures do
    result = classifier.call(candidate(target_key: '1-50SL-M25-F'))

    expect(result['review_reasons']).to eq(['gender_change'])
    expect(result['review_required']).to be(true)
  end

  it "lists a pair across sessions as 'session_change'" do
    expect(reasons(candidate(target_key: '2-50SL-M25-M'))).to eq(['session_change'])
  end

  it "lists a pair where exactly one side is disqualified or without a time as 'outcome_change'", :aggregate_failures do
    expect(reasons(candidate(disqualified: true))).to eq(['outcome_change'])
    expect(reasons(candidate(seconds: 0, hundredths: 0))).to eq(['outcome_change'])
    expect(reasons(candidate(merge_target_disqualified: true))).to eq(['outcome_change'])
    expect(reasons(candidate(merge_target_timeless: true))).to eq(['outcome_change'])
    expect(reasons(candidate(disqualified: true, merge_target_timeless: true))).to be_empty
  end

  it 'tells none of them without both sides (no target, or a row stored before the fields existed)', :aggregate_failures do
    expect(reasons(candidate(merge_target_import_key: nil, merge_target_program_key: nil, disqualified: true))).to be_empty
    expect(reasons(candidate(disqualified: true).except('merge_target_timeless', 'merge_target_disqualified'))).to be_empty
    expect(reasons(candidate(target_key: '2-50SL-M25-F').except('gender_code', 'session_order'))).to be_empty
  end
end
