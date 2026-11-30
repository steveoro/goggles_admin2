# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::OverwriteReviewClassifier do
  subject(:classifier) { described_class.new(season_id: 262) }

  let(:relation) { instance_double(ActiveRecord::Relation) }

  before(:each) do
    allow(GogglesDb::CategoryType).to receive(:where).and_return(relation)
    allow(relation).to receive(:order).and_return(relation)
    allow(relation).to receive(:pluck).with(:code).and_return(%w[U20 M20 M25 M30 M35])
  end

  def candidate(category:, target_category:, timing_delta: 0, state: 'target_unbound')
    {
      'category_code' => category,
      'merge_target_program_key' => "1-50SL-#{target_category}-M",
      'timing_delta_hundredths' => timing_delta,
      'target_state' => state,
      'merge_ambiguous' => false,
      'correct_result_count' => 0,
      'target_prebound' => false
    }
  end

  it 'does not flag adjacent under-20 to master-20 corrections' do
    result = classifier.call(candidate(category: 'U20', target_category: 'M20'))
    expect(result['review_required']).to be(false)
    expect(result['category_step_delta']).to eq(1)
  end

  it 'does not flag adjacent master category corrections' do
    result = classifier.call(candidate(category: 'M25', target_category: 'M30'))
    expect(result['review_required']).to be(false)
    expect(result['category_step_delta']).to eq(1)
  end

  it 'flags a two-step category jump' do
    result = classifier.call(candidate(category: 'M20', target_category: 'M30'))
    expect(result['review_required']).to be(true)
    expect(result['review_reasons']).to include('category_jump')
    expect(result['category_step_delta']).to eq(2)
  end

  it 'does not flag a timing difference of exactly two seconds' do
    result = classifier.call(candidate(category: 'M25', target_category: 'M30', timing_delta: 200))
    expect(result['review_reasons']).not_to include('timing_delta')
  end

  it 'flags a timing difference strictly over two seconds' do
    result = classifier.call(candidate(category: 'M25', target_category: 'M30', timing_delta: 201))
    expect(result['review_reasons']).to include('timing_delta')
  end

  it 'does not flag a target bound to its correct-program MIR' do
    row = candidate(category: 'M25', target_category: 'M30', state: 'target_bound').merge('correct_result_count' => 1)
    expect(classifier.call(row)).to include('review_required' => false, 'review_reasons' => [])
  end

  it 'flags a target row bound to a different MIR' do
    row = candidate(category: 'M25', target_category: 'M30', state: 'target_bound').merge('correct_result_count' => 1, 'target_prebound' => true)
    expect(classifier.call(row)['review_reasons']).to eq(['inconsistent_target_binding'])
  end

  it 'lists a correction moving the result to another team for review' do
    result = classifier.call(candidate(category: 'U20', target_category: 'M20').merge('team_change' => true))
    expect(result).to include('review_required' => true, 'review_reasons' => ['team_change'])
  end

  it 'does not flag a correction on the same team' do
    result = classifier.call(candidate(category: 'U20', target_category: 'M20').merge('team_change' => false))
    expect(result['review_reasons']).to eq([])
  end

  it 'adds the team change next to a conflicted target' do
    row = candidate(category: 'M25', target_category: 'M30', state: 'target_conflict').merge('team_change' => true)
    expect(classifier.call(row)['review_reasons']).to eq(%w[inconsistent_target_binding team_change])
  end

  it 'keeps structural ambiguity reasons' do
    row = candidate(category: 'M25', target_category: 'M30', state: 'target_conflict').merge('correct_result_count' => 2)
    result = classifier.call(row)
    expect(result['review_reasons']).to include('multiple_correct_results')
  end
end
