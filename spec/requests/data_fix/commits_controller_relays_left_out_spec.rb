# frozen_string_literal: true

require 'rails_helper'

# The relays Step 5 left out of the staging (category or gender unknown: a FICR crawl gives relays with a team and a
# time only) on the commit summary (0.20.56): the commit runs without them once the operator confirms it, never before.
# The preflight is the real one, on a source whose only problem is those relays.
RSpec.describe DataFix::CommitsController, :data_fix_commit do
  include AdminSignInHelpers

  let(:admin_user) { prepare_admin_user }
  let(:temp_dir) { Dir.mktmpdir }
  let(:pipeline) { pipeline_from_fixture('clean_fin', dir: File.join(temp_dir, 'results.new')) }
  let(:source_file) { pipeline.source_path }
  let(:not_staged) { 2 }
  let(:relays) do
    [{ 'program_key' => '1-M4X50MI-?-X', 'team' => 'NUOTO BETA', 'timing' => "1'59.78", 'reason' => 'category' },
     { 'program_key' => '1-M4X50MI-?-X', 'team' => 'NUOTO GAMMA', 'timing' => "2'02.50", 'reason' => 'category' }]
  end

  before(:each) do
    category_code = GogglesDb::CategoryType.where(season_id: 242, relay: false).pick(:code)
    programs = [{ 'session_order' => 1, 'event_key' => '50SL', 'event_code' => '50SL', 'category_code' => category_code, 'gender_code' => 'M', 'relay' => false }]
    populate = { 'binding_version' => Import::Phase5Populator::BINDING_VERSION,
                 'relay_categories' => { 'not_staged' => not_staged, 'unresolved' => not_staged, 'unresolved_relays' => relays.first(not_staged) } }
    events = [{ 'key' => '50SL', 'session_order' => 1 }]
    PhaseFileManager.new(pipeline.phase_path(4)).write!(data: { 'sessions' => [{ 'session_order' => 1, 'events' => events }] }, meta: {})
    PhaseFileManager.new(pipeline.phase_path(5)).write_payload!('name' => 'phase5', 'programs' => programs, '_meta' => { 'populate' => populate })
    GogglesDb::DataImportMeetingIndividualResult.create!(import_key: "1-50SL-#{category_code}-M/k", phase_file_path: source_file,
                                                         meeting_program_key: "1-50SL-#{category_code}-M", swimmer_key: 'k')
    allow(Import::Phase5Steps::ProgramRanks).to receive(:stale?).and_return(false)
    sign_in_admin(admin_user)
    allow_commit_guards
  end

  after(:each) { FileUtils.rm_rf(temp_dir) }

  def page = response.parsed_body

  describe 'GET /data_fix/commit_summary' do
    it 'names the relays left out and asks to confirm the commit without them, on the commit and on the rehearsal', :aggregate_failures do
      get data_fix_commit_summary_path(file_path: source_file)

      expect(page.css('#commit-summary-preflight li[data-preflight-error]').pluck('data-preflight-error')).to eq(['relays_not_staged'])
      listed = page.css('#commit-summary-relays-left-out li').map { |row| row.text.strip }
      expect(listed).to eq(["1-M4X50MI-?-X NUOTO BETA 1'59.78 (category unknown)", "1-M4X50MI-?-X NUOTO GAMMA 2'02.50 (category unknown)"])
      expect(page.at_css('#commit-summary-form input#commit-relays-ack')['required']).to be_present
      expect(page.at_css('label[for="commit-relays-ack"]').text).to eq(I18n.t('data_fix.commit_summary.relays_ack', count: 2))
      expect(page.at_css('#commit-rehearsal-form input#rehearsal-relays-ack')['required']).to be_present
      expect(page.at_css('#btn-commit-summary')['disabled']).to be_nil
    end

    context 'when every relay is staged' do
      let(:not_staged) { 0 }

      it 'asks nothing' do
        get data_fix_commit_summary_path(file_path: source_file)

        expect(page.css('#commit-relays-ack, #rehearsal-relays-ack, #commit-summary-relays-left-out')).to be_empty
        expect(page.css('#commit-summary-preflight li[data-preflight-error]')).to be_empty
      end
    end
  end

  describe 'POST /data_fix/commit_phase6' do
    it 'refuses the commit without the confirmation' do
      expect { post commit_phase6_path(file_path: source_file) }.not_to change(Ops::CommitReport, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#commit-relays-ack')).to be_present
      expect(enqueued_jobs).to be_empty
    end

    it 'queues it with the confirmation, kept on the report with the relays left out', :aggregate_failures do
      expect { post commit_phase6_path(file_path: source_file), params: { relays_ack: '1' } }.to change(Ops::CommitReport, :count).by(1)

      expect(enqueued_jobs.pluck(:job)).to eq([DataFixCommitJob])
      expect(last_report.preflight).to include('relays_ack' => true, 'errors' => [])
      expect(last_report.preflight['warnings'].sole).to include('code' => 'relays_not_staged', 'count' => 2)

      get data_fix_commit_report_path(last_report)
      expect(page.at_css('#commit-report-relays-left-out').text).to include(I18n.t('data_fix.commit_report.relays_left_out', count: 2), 'NUOTO BETA')
    end

    it 'keeps the tick when another problem refuses the commit' do
      phase5 = JSON.parse(File.read(pipeline.phase_path(5)))
      phase5['programs'].first['event_key'] = '100RA'
      File.write(pipeline.phase_path(5), JSON.generate(phase5))
      post commit_phase6_path(file_path: source_file), params: { relays_ack: '1' }

      expect(response).to have_http_status(:unprocessable_content)
      expect(page.at_css('#commit-relays-ack')['checked']).to be_present
      expect(page.at_css('#btn-commit-summary')['disabled']).to be_present
    end
  end

  describe 'the rehearsal' do
    it 'keeps the confirmation in its request' do
      post data_fix_rehearse_commit_path(file_path: source_file), params: { relays_ack: '1' }

      expect(DataFix::CommitRehearsal.for(source_file)).to have_attributes(status: 'queued', relays_ack?: true)
    end

    # (the card is a Turbo frame loading itself as soon as the summary is shown: it lost every confirmation before)
    it 'still asks for the confirmations when the card loads itself', :aggregate_failures do
      allow(DataFix::Guards).to receive(:check)
        .and_return(DataFix::Guards::Result.new(level: :warn, reasons: ['never checked'], verdict: nil, acknowledged: false))
      get data_fix_commit_rehearsal_path(file_path: source_file)

      expect(page.at_css('input#rehearsal-relays-ack')['required']).to be_present
      expect(page.at_css('input#rehearsal-drift-ack')).to be_present
    end

    it 'checks nothing again while it is pending (the card is polled every 2 seconds)' do
      post data_fix_rehearse_commit_path(file_path: source_file), params: { relays_ack: '1' }
      allow(Import::CommitPreflight).to receive(:new).and_call_original
      get data_fix_commit_rehearsal_path(file_path: source_file)

      expect(page.at_css('#btn-commit-rehearse')['disabled']).to be_present
      expect(Import::CommitPreflight).not_to have_received(:new)
    end
  end
end
