# frozen_string_literal: true

require 'rails_helper'

# Every issue code the Data-Fix verdicts and the commit preflight can emit is shown through
# data_fix.verdicts.issues.<code> (the preflight ones as preflight_<code>: Phase 5 verdict, stepper, commit summary);
# a missing key falls back to the humanized English code, also in Italian.
RSpec.describe 'Data-Fix issue labels' do # rubocop:disable RSpec/DescribeClass
  def codes_in(glob, pattern)
    Rails.root.glob(glob).flat_map { |file| File.read(file).scan(pattern).flatten }.uniq.sort
  end

  let(:verdict_codes) { codes_in('app/services/data_fix/verdicts/*.rb', /\b(?:blocked|review|info)!\(:(\w+)/) }
  let(:preflight_codes) { codes_in('app/strategies/import/commit_preflight.rb', /\b(?:error|warning)!\(:(\w+)/) }

  it 'finds the codes emitted by the verdicts and by the preflight' do
    expect(verdict_codes).to include('overwrite_selected', 'result_issues')
    expect(preflight_codes).to include('overwrite_snapshot_invalid', 'overwrite_timing_corrections',
                                       'overwrite_review_required', 'overwrite_purge_inactive')
  end

  it 'has a label in en and it for every code' do
    keys = verdict_codes.map { |code| "data_fix.verdicts.issues.#{code}" } +
           preflight_codes.map { |code| "data_fix.verdicts.issues.preflight_#{code}" }
    missing = %i[en it].flat_map { |locale| keys.reject { |key| I18n.exists?(key, locale) }.map { |key| "#{locale}: #{key}" } }

    expect(missing).to eq([])
  end
end
