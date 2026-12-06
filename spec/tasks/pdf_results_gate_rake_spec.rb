# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# 'pdf_results:gate' (plan phase E): the correction gate of a prepared re-import from the console, read-only. Meeting,
# LT4 and staging: CorrectionGateFixture (verdict stubbed clean).
RSpec.describe 'pdf_results:gate' do # rubocop:disable RSpec/DescribeClass
  include CorrectionGateFixture

  let(:task) { Rake::Task['pdf_results:gate'] }
  let!(:fixture) { build_comparison_meeting }
  let(:meeting) { fixture[:meeting] }
  let(:lt4) { comparison_lt4 }

  # [stdout, exit status (nil when the task does not exit)] of one run.
  def run_task(**env)
    env.each { |key, value| ENV[key.to_s] = value.to_s }
    task.reenable
    capture = StringIO.new
    original = $stdout
    $stdout = capture
    status = nil
    begin
      task.invoke
    rescue SystemExit => e
      status = e.status
    end
    [capture.string, status]
  ensure
    $stdout = original
  end

  before(:each) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('pdf_results:gate')
    allow(DataFix::Pipeline).to receive(:for).and_wrap_original do |original, *args, **options|
      original.call(*args, **options).tap do |pipeline|
        allow(pipeline).to receive(:verdict).with(5).and_return(DataFix::Verdict.build(phase: 5, status: 'clean'))
      end
    end
  end

  after(:each) do
    %w[lt4 meeting_id out].each { |key| ENV.delete(key) }
    cleanup_gate_source!
  end

  it 'prints a passing gate with its expected outcome and exits normally', :aggregate_failures do
    prepare_gate_source!(lt4:)
    output, status = run_task(lt4: gate_source_path, meeting_id: meeting.id)
    expect(status).to be_nil
    expect(output).to include('Gate: PASS', "Meeting: #{meeting.id}", 'Expected outcome:', 'Individual results: updated 7',
                              'PASS individual_targets')
  end

  it 'writes the gate result as JSON with out=' do
    prepare_gate_source!(lt4:)
    out = File.join(gate_dir, 'gate.json')
    expect(run_task(lt4: gate_source_path, meeting_id: meeting.id, out:).last).to be_nil
    expect(JSON.parse(File.read(out))).to include('status' => 'pass', 'meeting_id' => meeting.id, 'checks' => be_an(Array))
  end

  it 'exits with 1 when the gate fails, after printing the offending rows' do
    prepare_gate_source!(lt4:)
    staged_row(:rossi).update!(meeting_individual_result_id: nil)
    output, status = run_task(lt4: gate_source_path, meeting_id: meeting.id)
    expect(status).to eq(1)
    expect(output).to include('Gate: FAIL', 'FAIL individual_targets (1)', "untargeted | id #{fixture[:mirs][:rossi].id}")
  end

  it 'prints a gate that does not apply and exits normally' do
    prepare_gate_source!(lt4:, source: 'crawler')
    output, status = run_task(lt4: gate_source_path, meeting_id: meeting.id)
    expect(status).to be_nil
    expect(output).to include('Gate: NOT APPLICABLE (not_pdf_source)')
  end

  it 'refuses a source without its phase files' do
    prepare_gate_source!(lt4:, stage: false)
    File.delete(gate_phase_path(3))
    status = nil
    expect { status = run_task(lt4: gate_source_path, meeting_id: meeting.id).last }.to output(/Gate refused: .*missing: phase 3/).to_stderr
    expect(status).to eq(1)
  end

  it 'prints the usage without its arguments' do
    status = nil
    expect { status = run_task(lt4: '').last }.to output(/Usage: pdf_results:gate lt4=/).to_stderr
    expect(status).to eq(1)
  end
end
