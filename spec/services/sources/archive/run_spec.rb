# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::Archive::Run do
  let(:data_root) { Pathname.new(Dir.mktmpdir('archive-run-')).realpath }
  let(:lock_dir) { Dir.mktmpdir('archive-run-lock-') }

  before(:each) do
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    Sources::Cleanup::ApplyLock.lock_dir = lock_dir
  end

  after(:each) do
    Sources::Cleanup::ApplyLock.lock_dir = nil
    FileUtils.rm_rf([data_root, lock_dir])
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
  end

  def write(relative, content = '')
    path = data_root.join(relative)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, content)
    path
  end

  def run(relative, direction) = described_class.new(relative:, direction:, data_root:).call

  describe 'Archive' do
    it 'archives a results set as a whole, purges its staged rows and records the move' do
      %w[X.json X-lt4.json X-lt4-phase1.json X-lt4.orig.json].each { |name| write("results.new/262/#{name}") }
      staged = FactoryBot.create(:data_import_meeting_individual_result, phase_file_path: data_root.join('results.new/262/X-lt4.json').to_s)
      result = run('results.new/262/X.json', :archive)
      expect(result).to have_attributes(status: :done, destination: 'results.done/262')
      expect(Dir.children(data_root.join('results.done/262')).sort).to eq(%w[X-lt4-phase1.json X-lt4.json X-lt4.orig.json X.json])
      expect(Dir.children(data_root.join('results.new/262'))).to be_empty
      expect(GogglesDb::DataImportMeetingIndividualResult.exists?(staged.id)).to be(false)
      expect(result.run_dir).to start_with('results.backup/262/archive-')
      expect(File.read(data_root.join(result.run_dir, 'MOVES.txt')).lines.size).to eq(4)
    end

    it 'records one event with the moves' do
      write('calendar.new/262/c.csv', 'A')
      run('calendar.new/262/c.csv', :archive)
      event = Ops::Event.where(kind: 'sources.file_archived').sole
      expect(event).to have_attributes(level: 'success', season_id: 262, subject_key: 'calendar.new/262/c.csv')
      expect(event.data['moves']).to eq([['calendar.new/262/c.csv', 'calendar.done/262/c.csv']])
    end

    it 'archives a set in review or with edits, refuses one being committed (nothing moves)' do
      write('results.new/262/X.json')
      source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'X', stage: 'committing')
      expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :committing)
      expect(data_root.join('results.new/262/X.json')).to exist
      source.update!(stage: 'needs_review')
      FactoryBot.create(:ops_phase_verdict, pipeline_source: source, operator_edited_at: Time.current)
      expect(run('results.new/262/X.json', :archive).status).to eq(:done)
    end

    it 'refuses a set leased or with a pending run' do
      write('results.new/262/X.json')
      source = FactoryBot.create(:ops_pipeline_source, season_id: 262, base: 'X', stage: 'new', lease_owner: 'job:1',
                                                       lease_expires_at: 5.minutes.from_now)
      expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :leased)
      source.update!(lease_owner: nil, lease_expires_at: nil)
      Ops::PipelineRun.create!(pipeline_source: source, subject_key: 'X', kind: 'prepare', origin: 'operator', status: 'running')
      expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :prepare_busy)
      expect(data_root.join('results.new/262/X.json')).to exist
    end

    it 'sends an identical copy to the duplicates folder and refuses a different file under a taken name' do
      write('manifests/262/manifest-M.pdf', 'A')
      write('manifests.done/262/manifest-M.pdf', 'A')
      write('manifests/262/manifest-N.pdf', 'B')
      write('manifests.done/262/manifest-N.pdf', 'C')
      result = run('manifests/262/manifest-M.pdf', :archive)
      expect(result.outcomes.map(&:status)).to eq([:duplicate])
      expect(Dir.glob(data_root.join('results.backup/262/archive-*/duplicates/manifests/manifest-M.pdf'))).to be_present
      expect(run('manifests/262/manifest-N.pdf', :archive)).to have_attributes(status: :refused, reason: :name_collision)
      expect(data_root.join('manifests/262/manifest-N.pdf')).to exist
    end

    it 'refuses the whole set when one of its files collides with a different one' do
      write('results.new/262/X.json', 'A')
      write('results.new/262/X-lt4.json', 'B')
      write('results.done/262/X-lt4.json', 'C')
      expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :name_collision)
      expect(data_root.join('results.new/262/X.json')).to exist
    end

    it 'archives a leftover of a committed set next to it' do
      write('results.done/262/Y-lt4.json')
      write('results.new/262/Y-lt4.log', 'log')
      expect(run('results.new/262/Y-lt4.log', :archive)).to have_attributes(status: :done, destination: 'results.done/262')
      expect(data_root.join('results.done/262/Y-lt4.log')).to exist
    end
  end

  describe 'Move back' do
    it 'moves back a PDF with its siblings, and a results set only when the Archive button put it there' do
      write('pdfs.done/262/R-res.pdf')
      write('pdfs.done/262/R-res.txt')
      write('results.done/262/C.json') # (C: put there by a commit)
      expect(run('pdfs.done/262/R-res.pdf', :move_back)).to have_attributes(status: :done, destination: 'pdfs/262')
      expect(Dir.children(data_root.join('pdfs/262')).sort).to eq(%w[R-res.pdf R-res.txt])
      expect(run('results.done/262/C.json', :move_back)).to have_attributes(status: :refused, reason: :committed_set)
      write('results.new/262/X.json')
      run('results.new/262/X.json', :archive)
      result = run('results.done/262/X.json', :move_back)
      expect(result).to have_attributes(status: :done, destination: 'results.new/262')
      expect(result.run_dir).to start_with('results.backup/262/moveback-')
      expect(Ops::Event.where(kind: 'sources.file_moved_back').count).to eq(2)
    end

    it 'refuses to move back an archived crawl file next to a set a commit put in results.done' do
      %w[C-lt4.json C-lt4-phase1.json].each { |name| write("results.done/262/#{name}") }
      write('results.new/262/C.json')
      expect(run('results.new/262/C.json', :archive).status).to eq(:done)
      expect(run('results.done/262/C.json', :move_back)).to have_attributes(status: :refused, reason: :committed_set)
      expect(Dir.children(data_root.join('results.done/262')).sort).to eq(%w[C-lt4-phase1.json C-lt4.json C.json])
    end

    it 'refuses to move back a set committed again after the button archived it' do
      write('results.new/262/X.json')
      run('results.new/262/X.json', :archive)
      FactoryBot.create(:ops_commit_report, season_id: 262, source_base: 'X', status: 'committed', finished_at: 1.minute.from_now)
      expect(run('results.done/262/X.json', :move_back)).to have_attributes(status: :refused, reason: :committed_set)
    end

    it 'refuses any name taken on a Move back, and a group-less file' do
      write('calendar.done/262/c.csv', 'A')
      write('calendar.new/262/c.csv', 'A')
      expect(run('calendar.done/262/c.csv', :move_back)).to have_attributes(status: :refused, reason: :name_collision)
      write('results.new/262/0001-X-lt4.sql')
      expect(run('results.new/262/0001-X-lt4.sql', :archive)).to have_attributes(status: :refused, reason: :not_archivable)
      expect(run('calendar.new/262/c.csv', :move_back)).to have_attributes(status: :refused, reason: :not_archivable)
    end
  end

  describe 'the click-time checks' do
    it 'refuses while a clean-up apply holds the season' do
      write('calendar.done/262/c.csv', 'A')
      Sources::Cleanup::ApplyLock.new(262).synchronize do
        expect(run('calendar.done/262/c.csv', :move_back)).to have_attributes(status: :refused, reason: :apply_running)
      end
      expect(data_root.join('calendar.done/262/c.csv')).to exist
    end

    it 'refuses a file gone since the page was shown, outside the data root, or without the ops DB' do
      expect(run('results.new/262/gone.json', :archive)).to have_attributes(status: :refused, reason: :missing)
      expect(run('../outside.json', :archive)).to have_attributes(status: :refused)
      write('calendar.new/262/c.csv')
      allow(Ops).to receive(:available?).and_return(false)
      expect(run('calendar.new/262/c.csv', :archive)).to have_attributes(status: :refused, reason: :ops_unavailable)
    end

    it 'refuses a set whose meeting is being crawled and a manifest being extracted' do
      write('results.new/262/X.json', JSON.generate('layoutType' => 2, 'meetingURL' => 'https://example.org/x?id=150091'))
      allow(SeasonBoard::DiskIndex).to receive(:new).and_return(instance_double(SeasonBoard::DiskIndex, fin_event_id_for_base: '150091'))
      SeasonBoard::ActivityLog.new.start!('150091', kind: :crawl, label: 'X')
      expect(run('results.new/262/X.json', :archive)).to have_attributes(status: :refused, reason: :busy_activity)
      write('manifests/262/manifest-M.pdf')
      Ops::PipelineRun.create!(subject_key: 'manifest-M.pdf', kind: 'extract', origin: 'auto', status: 'queued')
      expect(run('manifests/262/manifest-M.pdf', :archive)).to have_attributes(status: :refused, reason: :busy_activity)
      expect([data_root.join('results.new/262/X.json'), data_root.join('manifests/262/manifest-M.pdf')]).to all(exist)
    end

    it 'refuses a symlink' do
      target = write('calendar.new/262/real.csv')
      File.symlink(target, data_root.join('calendar.new/262/link.csv'))
      expect(run('calendar.new/262/link.csv', :archive)).to have_attributes(status: :refused, reason: :symlink)
    end
  end
end
