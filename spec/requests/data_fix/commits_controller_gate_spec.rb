# frozen_string_literal: true

require 'rails_helper'

# Plan phase E on the commit summary: the correction gate card (lazy frame), the extra confirmation of a Commit while
# the gate fails, and the commit rehearsal (button, polled card, SQL download). The gate itself is stubbed here
# (DataFix::CorrectionGate has its own spec); the source is a structure-only one.
RSpec.describe DataFix::CommitsController, :data_fix_commit do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:temp_dir) { Dir.mktmpdir }
  let(:new_dir) { File.join(temp_dir, 'results.new', '262').tap { |dir| FileUtils.mkdir_p(dir) } }
  let(:source_file) { File.join(new_dir, 'gate_meeting-lt4.json') }
  let(:season) { FactoryBot.create(:season) }
  let(:swimming_pool) { FactoryBot.create(:swimming_pool) }
  let(:phase1_data) do
    {
      'season_id' => season.id, 'name' => 'Gate Spec Meeting', 'code' => "specgate#{rand(100_000)}", 'header_year' => '2026/2027',
      'header_date' => '2026-10-24', 'edition' => 1, 'edition_type_id' => GogglesDb::EditionType::ORDINAL_ID,
      'timing_type_id' => GogglesDb::TimingType::AUTOMATIC_ID, 'dateYear1' => 2026, 'dateMonth1' => 10, 'dateDay1' => 24,
      'meeting_session' => [
        { 'id' => nil, 'description' => 'Session 1', 'session_order' => 1, 'scheduled_date' => '2026-10-24',
          'day_part_type_id' => GogglesDb::DayPartType::MORNING_ID,
          'swimming_pool' => { 'id' => swimming_pool.id, 'name' => swimming_pool.name, 'nick_name' => swimming_pool.nick_name,
                               'address' => swimming_pool.address, 'pool_type_id' => swimming_pool.pool_type_id,
                               'lanes_number' => swimming_pool.lanes_number, 'city_id' => swimming_pool.city_id } }
      ]
    }
  end
  let(:gate_result) { DataFix::CorrectionGate::Result }
  let(:failed_check) do
    DataFix::CorrectionGate::Problem.check('individual_targets', [{ 'problem' => 'untargeted', 'id' => 123, 'event' => '100SL', 'name' => 'ROSSI MARIO 1980',
                                                                    'source_time' => "1'02.30" }])
  end
  let(:outcome) do
    { 'individual' => { 'updated' => 7, 'changed' => 2, 'by_field' => { 'program' => 2 }, 'moved' => 2, 'moved_by' => { 'category' => 1, 'gender' => 1 },
                        'created' => 1, 'deleted' => 0, 'deleted_ids' => [], 'untouched' => 0, 'laps_added' => 2 },
      'relays' => { 'updated' => 1, 'changed' => 0, 'by_field' => {}, 'moved' => 0, 'moved_by' => {}, 'created' => 0, 'deleted' => 0,
                    'deleted_ids' => [], 'untouched' => 0, 'relay_swimmers_added' => 0, 'relay_laps_added' => 0 },
      'entities' => { 'new_teams' => 0, 'new_affiliations' => 0, 'new_swimmers' => 1, 'new_badges' => 0, 'badge_team_changes' => 0 } }
  end
  let(:passing_gate) { gate_result.build(checks: [DataFix::CorrectionGate::Problem.check('meeting', [])], outcome:, meeting_id: 20_147) }
  let(:failing_gate) { gate_result.build(checks: [DataFix::CorrectionGate::Problem.check('meeting', []), failed_check], outcome:, meeting_id: 20_147) }

  before(:each) do
    File.write(source_file, JSON.pretty_generate('_meta' => { 'meeting_only' => true }, 'layoutType' => 4,
                                                 'meetingName' => 'Gate Spec Meeting', 'events' => []))
    PhaseFileManager.new(source_file.sub('.json', '-phase1.json')).write!(data: phase1_data, meta: { 'generator' => 'spec' })
    sign_in_admin(admin_user)
    allow_commit_guards
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  def page = response.parsed_body

  describe 'the correction gate card' do
    it 'is a lazy frame of the summary' do
      get data_fix_commit_summary_path(file_path: source_file)
      frame = page.at_css('turbo-frame#commit-summary-gate')
      expect(frame).to be_present
      expect(frame['src']).to eq(data_fix_commit_gate_path(file_path: source_file))
      expect(frame['loading']).to eq('lazy')
    end

    it 'says why the gate does not apply (a source not extracted from a PDF)' do
      get data_fix_commit_gate_path(file_path: source_file)
      expect(response).to be_successful
      expect(page.at_css('#commit-gate-status').text.strip).to eq(I18n.t('data_fix_gate.gate.statuses.not_applicable'))
      expect(page.at_css('#commit-gate-not-applicable').text.strip).to eq(I18n.t('data_fix_gate.gate.reasons.not_pdf_source'))
      expect(page.at_css('#commit-gate-ack')).to be_nil
    end

    it 'shows a passing gate with its expected outcome, without the confirmation', :aggregate_failures do
      allow(DataFix::CorrectionGate).to receive(:cached).and_return(passing_gate)
      get data_fix_commit_gate_path(file_path: source_file)
      expect(page.at_css('[data-correction-gate="pass"]')).to be_present
      cells = page.at_css('#commit-gate-outcome tr[data-outcome-count="created"]').css('td').map { |cell| cell.text.strip }
      expect(cells).to eq([I18n.t('data_fix_gate.gate.outcome.counts.created'), '1', '0'])
      expect(page.at_css('[data-outcome-details="individual"]').text).to include(I18n.t('data_fix_gate.gate.outcome.move_reasons.category'))
      expect(page.at_css('#commit-gate-passed')).to be_present
      expect(page.at_css('#commit-gate-ack')).to be_nil
    end

    it 'lists the failed checks with their rows and adds the required confirmation to the Commit form', :aggregate_failures do
      allow(DataFix::CorrectionGate).to receive(:cached).and_return(failing_gate)
      get data_fix_commit_gate_path(file_path: source_file, refresh: 1)
      expect(DataFix::CorrectionGate).to have_received(:cached).with(hash_including(refresh: true))
      check = page.at_css('#commit-gate-check-individual_targets')
      expect(check.text).to include(I18n.t('data_fix_gate.gate.problems.untargeted'), '123', 'ROSSI MARIO 1980', "1'02.30")
      ack = page.at_css('input#commit-gate-ack')
      expect(ack['form']).to eq('commit-summary-form')
      expect(ack['required']).to be_present
    end
  end

  describe 'POST /data_fix/commit_phase6 with a failed gate' do
    before(:each) { allow(DataFix::CorrectionGate).to receive(:cached).and_return(failing_gate) }

    it 'refuses the commit without the confirmation' do
      expect { post commit_phase6_path(file_path: source_file) }.not_to change(Ops::CommitReport, :count)
      expect(response).to redirect_to(data_fix_commit_summary_path(file_path: source_file))
      expect(flash[:alert]).to eq(I18n.t('data_fix_gate.commit.ack_required', count: 1))
      expect(enqueued_jobs).to be_empty
    end

    it 'queues the commit with the confirmation, stored on the report' do
      expect { post commit_phase6_path(file_path: source_file), params: { gate_ack: '1' } }.to change(Ops::CommitReport, :count).by(1)
      expect(last_report.preflight['correction_gate']).to include('status' => 'fail', 'acknowledged' => true, 'failed_checks' => ['individual_targets'])
      expect(enqueued_jobs.pluck(:job)).to eq([DataFixCommitJob])
    end
  end

  it 'needs no confirmation for a passing gate' do
    allow(DataFix::CorrectionGate).to receive(:cached).and_return(passing_gate)
    expect { post commit_phase6_path(file_path: source_file) }.to change(Ops::CommitReport, :count).by(1)
    expect(last_report.preflight['correction_gate']).to include('status' => 'pass', 'acknowledged' => false)
  end

  describe 'the commit rehearsal' do
    let(:rehearsal) { DataFix::CommitRehearsal.for(source_file) }

    it 'shows the button in its own polled card of the summary' do
      get data_fix_commit_summary_path(file_path: source_file)
      frame = page.at_css('[data-controller="live-frames"] turbo-frame#commit-summary-rehearsal')
      expect(frame['src']).to eq(data_fix_commit_rehearsal_path(file_path: source_file))
      expect(page.at_css("form[action='#{data_fix_rehearse_commit_path(file_path: source_file)}'] #btn-commit-rehearse")).to be_present
    end

    it 'queues a rehearsal on the commit job (no commit report), then shows it as pending', :aggregate_failures do
      expect { post data_fix_rehearse_commit_path(file_path: source_file) }.not_to change(Ops::CommitReport, :count)
      expect(response).to redirect_to(data_fix_commit_summary_path(file_path: source_file, anchor: 'commit-summary-rehearsal'))
      expect(enqueued_jobs.sole).to include(job: DataFixCommitJob)
      expect(enqueued_jobs.sole[:args].first).to include('rehearsal_source' => source_file)
      expect(rehearsal).to have_attributes(status: 'queued', requested_by_user_id: admin_user.id)

      get data_fix_commit_rehearsal_path(file_path: source_file)
      expect(page.at_css('[data-live-busy="true"]')).to be_present
      expect(page.at_css('#btn-commit-rehearse')['disabled']).to be_present
    end

    it 'refuses a second request while one is pending' do
      2.times { post data_fix_rehearse_commit_path(file_path: source_file) }
      expect(flash[:warning]).to eq(I18n.t('data_fix_gate.rehearsal.busy'))
      expect(enqueued_jobs.size).to eq(1)
    end

    it 'is refused by blocking guards, like the commit' do
      allow(DataFix::Guards).to receive(:check)
        .and_return(DataFix::Guards::Result.new(level: :block, reasons: ['remote ahead'], verdict: nil, acknowledged: false))
      post data_fix_rehearse_commit_path(file_path: source_file)
      expect(flash[:error]).to include('remote ahead')
      expect(enqueued_jobs).to be_empty
      expect(rehearsal.status).to be_nil
    end

    it 'shows a finished rehearsal: statements by table, checks and the SQL download', :aggregate_failures do
      DataFix::CommitRehearsal.request!(source_path: source_file, file_path: source_file, user_id: admin_user.id)
      sql = "-- header\nUPDATE `meeting_individual_results` SET `rank`=1 WHERE `id`=1;\nDELETE FROM `laps` WHERE `id`=2;\nROLLBACK;"
      outcome = DataFix::CommitRunner::Rehearsal.new(state: 'rehearsed', stats: { mirs_updated: 1, errors: [] }, sql:, error_message: nil,
                                                     first_error_phase: nil, meeting_id: 1,
                                                     checks: [{ 'key' => 'duplicate_results', 'count' => 0, 'ids' => [] }])
      rehearsal.perform(job_id: 'x') { outcome }

      get data_fix_commit_rehearsal_path(file_path: source_file)
      expect(page.at_css('#commit-rehearsal-status').text.strip).to eq(I18n.t('data_fix_gate.rehearsal.statuses.rehearsed'))
      expect(page.at_css('tr[data-statement-table="meeting_individual_results"]').css('td').map { |cell| cell.text.strip })
        .to eq(%w[meeting_individual_results 0 1 0])
      expect(page.at_css('tr[data-statement-table="laps"]').css('td').last.text.strip).to eq('1')
      expect(page.at_css('[data-rehearsal-check="duplicate_results"]')).to be_present

      get data_fix_commit_rehearsal_sql_path(file_path: source_file)
      expect(response.media_type).to eq('text/plain')
      expect(response.headers['Content-Disposition']).to include('attachment', 'gate_meeting-lt4-rehearsal.sql')
      expect(response.body).to eq(sql)
    end

    # Meeting 20158: "Programs with a swimmer twice" was a red text line next to a green status badge (0.20.6).
    describe 'a finished rehearsal with failing checks' do
      def show_rehearsal_with(checks)
        DataFix::CommitRehearsal.request!(source_path: source_file, file_path: source_file, user_id: admin_user.id)
        outcome = DataFix::CommitRunner::Rehearsal.new(state: 'rehearsed', stats: { errors: [] }, sql: 'ROLLBACK;', error_message: nil,
                                                       first_error_phase: nil, meeting_id: 1, checks:)
        rehearsal.perform(job_id: 'x') { outcome }
        get data_fix_commit_rehearsal_path(file_path: source_file)
      end

      it 'shouts DUPLICATES DETECTED for a swimmer twice in a program, with the alert and a non-green status', :aggregate_failures do
        show_rehearsal_with([{ 'key' => 'duplicate_results', 'count' => 2, 'ids' => [302_338, 302_445] },
                             { 'key' => 'empty_programs', 'count' => 0, 'ids' => [] }])

        badge = page.at_css('#commit-rehearsal-issues')
        expect(badge['class'].split).to include('bg-danger', 'text-black', 'fw-bold')
        expect(badge.text.strip).to eq(I18n.t('data_fix_gate.rehearsal.alert.duplicates_badge'))
        expect(page.at_css('#commit-rehearsal-alert[role="alert"]').text).to include(I18n.t('data_fix_gate.rehearsal.alert.duplicates_title'),
                                                                                     I18n.t('data_fix_gate.rehearsal.alert.duplicates_hint'))
        status_classes = page.at_css('#commit-rehearsal-status')['class'].split
        expect(status_classes).to include('text-bg-warning')
        expect(status_classes).not_to include('text-bg-success')
        expect(page.at_css('[data-commit-rehearsal-status]')['class'].split).to include('border-danger')
        expect(page.at_css('[data-rehearsal-check="duplicate_results"] .badge.text-bg-danger').text.strip).to eq('2')
        expect(page.at_css('[data-rehearsal-check="empty_programs"] .badge')).to be_nil
      end

      it 'shouts ISSUES DETECTED for any other failing check' do
        show_rehearsal_with([{ 'key' => 'empty_programs', 'count' => 1, 'ids' => [9] }])

        expect(page.at_css('#commit-rehearsal-issues').text.strip).to eq(I18n.t('data_fix_gate.rehearsal.alert.issues_badge'))
        expect(page.at_css('#commit-rehearsal-alert').text).to include(I18n.t('data_fix_gate.rehearsal.alert.issues_title'))
      end

      # (0.20.58) The relays the source prints without members are saved as they are: nothing to fix, nothing to shout.
      it 'only informs about the relays the source gives without swimmers', :aggregate_failures do
        show_rehearsal_with([{ 'key' => 'relays_without_swimmers', 'count' => 0, 'ids' => [] },
                             { 'key' => 'relays_bare_in_source', 'count' => 63, 'ids' => [48_210] }])

        expect(page.at_css('#commit-rehearsal-issues')).to be_nil
        expect(page.at_css('#commit-rehearsal-alert')).to be_nil
        expect(page.at_css('#commit-rehearsal-status')['class'].split).to include('text-bg-success')
        line = page.at_css('[data-rehearsal-check="relays_bare_in_source"]')
        expect(line.text).to include(I18n.t('data_fix_gate.rehearsal.checks.relays_bare_in_source'), '63')
        expect(line.at_css('.text-bg-danger')).to be_nil
      end

      it 'stays quiet (green status, no badge, no alert) when every check passes', :aggregate_failures do
        show_rehearsal_with([{ 'key' => 'duplicate_results', 'count' => 0, 'ids' => [] }])

        expect(page.at_css('#commit-rehearsal-issues')).to be_nil
        expect(page.at_css('#commit-rehearsal-alert')).to be_nil
        expect(page.at_css('#commit-rehearsal-status')['class'].split).to include('text-bg-success')
      end
    end

    it 'answers 404 for the SQL of a source never rehearsed' do
      get data_fix_commit_rehearsal_sql_path(file_path: source_file)
      expect(response).to have_http_status(:not_found)
    end
  end
end
