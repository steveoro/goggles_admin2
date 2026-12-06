# frozen_string_literal: true

require 'rails_helper'

# The commit report shows the correction gate outcome recorded by the Commit click (preflight['correction_gate']).
RSpec.describe 'Commit report gate line' do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }

  before(:each) { sign_in_admin(admin_user) }

  def report_with(gate)
    Ops::CommitReport.create!(source_base: 'spec-gate', source_path: '/tmp/spec-gate-lt4.json', status: 'committed', requested_by_user_id: admin_user.id,
                              requested_at: Time.current, preflight: gate ? { 'correction_gate' => gate } : {})
  end

  def gate_line(gate)
    get(data_fix_commit_report_path(report_with(gate)))
    response.parsed_body.at_css('#commit-report-gate')
  end

  it 'says that the gate passed' do
    expect(gate_line('status' => 'pass', 'acknowledged' => false).text).to include(I18n.t('data_fix_gate.report.pass'))
  end

  it 'says that a failed gate was acknowledged and names the failed checks' do
    text = gate_line('status' => 'fail', 'acknowledged' => true, 'failed_checks' => %w[individual_targets relay_moves]).text

    expect(text).to include(I18n.t('data_fix_gate.report.fail_acknowledged'), I18n.t('data_fix_gate.gate.checks.individual_targets'),
                            I18n.t('data_fix_gate.gate.checks.relay_moves'))
  end

  it 'says when the gate did not apply, and shows nothing for a report without a gate record' do
    expect(gate_line('status' => 'not_applicable', 'acknowledged' => false).text).to include(I18n.t('data_fix_gate.report.not_applicable'))
    expect(gate_line(nil)).to be_nil
  end
end
