# frozen_string_literal: true

require 'rails_helper'

# F5 (0.20.36): a team printed two ways that needs the operator's answer blocks Phase 2; an alias key is not a new team.
RSpec.describe DataFix::Verdicts::Phase2 do
  let(:tmp_dir) { Dir.mktmpdir('verdict2-') }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: tmp_dir) }
  let(:bound_id) { Array(phase2_data['teams']).first['team_id'] }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def phase2_data = PhaseFileManager.new(pipeline.phase_path(2)).data

  def verdict = described_class.new(pipeline.reload!).call

  def add_teams!(*teams)
    data = phase2_data
    data['teams'] += teams
    PhaseFileManager.new(pipeline.phase_path(2)).write!(data:, meta: { 'generator' => 'spec' })
  end

  it 'blocks on a new team key that is a bound one cut short until the operator answers' do
    add_teams!({ 'key' => 'ZZ Gamma Nuoto Master Club', 'team_id' => bound_id }, { 'key' => 'ZZ Gamma Nuoto Master Clu', 'team_id' => nil })
    expect(verdict).to be_blocked
    expect(verdict.issues.find { |issue| issue['code'] == 'team_twins' }).to include('count' => 1)

    data = phase2_data
    data['teams'].last['alias_of'] = 'ZZ Gamma Nuoto Master Club'
    PhaseFileManager.new(pipeline.phase_path(2)).write!(data:, meta: { 'generator' => 'spec' })
    expect(verdict.issues.pluck('code')).not_to include('team_twins')
    expect(verdict.new_entities['teams'].pluck('key')).not_to include('ZZ Gamma Nuoto Master Clu')
  end

  it 'counts two new keys of one team (cut in the middle of a word) as one new team, without asking' do
    add_teams!({ 'key' => 'ZZ Polisportiva Fantasia Acquatica', 'team_id' => nil }, { 'key' => 'ZZ Polisportiva Fantasia Acquat', 'team_id' => nil })
    expect(verdict.issues.pluck('code')).not_to include('team_twins')
    expect(verdict.counts).to include('aliases' => 1)
    expect(verdict.new_entities['teams'].pluck('key')).not_to include('ZZ Polisportiva Fantasia Acquat')
  end
end
