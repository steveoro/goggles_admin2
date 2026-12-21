# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# 'recompute:ranks' after the Recompute::Ranks extraction (phase 11): same console text and same SQL as the code it
# replaced (baseline recorded on goggles_test before the change, meeting and season runs: identical bytes, only the
# folder and the file prefix differ). SCRIPT_OUTPUT_DIR is a temp dir; nothing is run on the DB (simulate).
RSpec.describe 'recompute:ranks' do # rubocop:disable RSpec/DescribeClass
  let(:data_root) { Pathname.new(Dir.mktmpdir) }
  let(:task) { Rake::Task['recompute:ranks'] }
  let(:meeting) { FactoryBot.create(:meeting) }

  before(:each) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('recompute:ranks')
    stub_const('SCRIPT_OUTPUT_DIR', data_root.join('results.new'))
    task.reenable
    Rake::Task['merge:check_needed_dirs'].reenable
  end

  after(:each) do
    FileUtils.rm_rf(data_root)
    %w[meeting season simulate index].each { |key| ENV.delete(key) }
  end

  it 'prints the same progress lines and writes the Recompute::Ranks SQL (held, simulate)' do
    program = health_individual_program(meeting)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 40, hundredths: 0, rank: 1)
    FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds: 30, hundredths: 0, rank: 2)
    ENV['meeting'] = meeting.id.to_s
    expected_sql = Recompute::Ranks.new(meeting: GogglesDb::Meeting.find(meeting.id)).call.sql_log
    output = capture_stdout_of { task.invoke }

    description = "Meeting 1/1, ID #{meeting.id} '#{meeting.description}', MIRs: 2, MRRs: 0, rank updates: 2"
    expect(output).to include("*** Task: recompute:ranks - season  ***\n", "\r\n- SIMULATE...............: ✔\n",
                              "- 1 meetings found.\n\n", "- #{description}\n", "\r\nGenerating file '",
                              '>>> NOTHING WAS DONE TO THE DB', "Done.\n")
    file = Dir.glob(data_root.join('results.new/misc/*-recompute_ranks.sql').to_s).sole
    expect(File.basename(file)).to match(/\A\d{4}-#{meeting.season_id}-recompute_ranks\.sql\z/)
    expect(File.binread(file)).to eq("#{expected_sql.join("\r\n")}\n")
    expect(expected_sql.grep(/\AUPDATE/).size).to eq(2)
  end

  describe 'on a meeting of a FINA or LEN season (official places: the typed text is asked)' do
    let(:meeting) do
      FactoryBot.create(:meeting, season: FactoryBot.create(:season, season_type: GogglesDb::SeasonType.find_by(code: 'MASFINA')))
    end
    let(:token) { "RERANK FINA #{meeting.id}" }

    before(:each) do
      program = health_individual_program(meeting)
      [[40, 1], [30, 7]].each do |seconds, rank|
        FactoryBot.create(:meeting_individual_result, meeting_program: program, minutes: 0, seconds:, hundredths: 0, rank:)
      end
      ENV['meeting'] = meeting.id.to_s
    end

    def invoke_answering(answer)
      original = $stdin
      $stdin = StringIO.new(answer)
      status = nil
      output = capture_stdout_of do
        task.invoke
      rescue SystemExit => e
        status = e.status
      end
      [output, status]
    ensure
      $stdin = original
    end

    def scripts = Dir.glob(data_root.join('results.new/misc/*-recompute_ranks.sql').to_s)

    it 'writes nothing without the typed text (a plain y, or no answer at all)', :aggregate_failures do
      ["y\n", ''].each do |answer|
        task.reenable
        output, status = invoke_answering(answer)
        expect(status).to eq(0)
        expect(output).to include(I18n.t('maintenance.operations.ranks_recompute.warnings.international', federation: 'FINA'),
                                  "Type '#{token}' to proceed: ", 'Nothing written.')
        expect(output).not_to include('Generating file')
        expect(scripts).to be_empty
      end
    end

    it 'writes the script after the typed text', :aggregate_failures do
      output, status = invoke_answering("#{token}\n")
      expect(status).to be_nil
      expect(output).to include("Type '#{token}' to proceed: ", "\r\nGenerating file '", "Done.\n")
      expect(scripts.size).to eq(1)
    end
  end

  def capture_stdout_of
    buffer = StringIO.new
    original = $stdout
    $stdout = buffer
    yield
    buffer.string
  ensure
    $stdout = original
  end
end
