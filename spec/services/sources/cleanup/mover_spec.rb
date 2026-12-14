# frozen_string_literal: true

require 'rails_helper'
require_relative 'cleanup_fixtures'

# 0.20.9: the protected names a single caller (SeasonBoard::ResultsHandover) may move, and the backup folder prefix.
RSpec.describe Sources::Cleanup::Mover do
  include CleanupFixtures

  let(:data_dir) { File.realpath(Dir.mktmpdir('cleanup-mover-')) }
  let(:guard) { Sources::FileGuard.new(root: data_dir) }
  let(:now) { Time.utc(2026, 12, 9, 10, 15, 0) }

  after(:each) { FileUtils.rm_rf(data_dir) }

  def mover(**options)
    run_folder = Sources::Cleanup::RunFolder.new(root: data_dir, season_id: 262, now:, **options.slice(:prefix))
    described_class.new(guard:, run_folder:, **options.except(:prefix))
  end

  # 0.20.18: Move back (Sources::Archive::Run)
  it 'moves a file out of a .done folder only when built for it (from_done), never an SQL script' do
    done = write_file('pdfs.done', 'a-res.pdf', '%PDF')
    expect(mover.call(done, dir: File.join(data_dir, 'pdfs/262'))).to have_attributes(status: :skipped, reason: :file_policy)
    back = mover(from_done: true, prefix: 'moveback-')
    expect(back.call(done, dir: File.join(data_dir, 'pdfs/262'))).to have_attributes(status: :moved, to: File.join(data_dir, 'pdfs/262/a-res.pdf'))
    expect(File.read(File.join(data_dir, 'results.backup/262/moveback-20261209-101500/MOVES.txt'))).to include('pdfs.done/262/a-res.pdf -> pdfs/262/a-res.pdf')
    sql = write_file('results.done', '0001-x-lt4.sql', 'SELECT 1;')
    expect(back.call(sql, dir: File.join(data_dir, 'results.new/262'))).to have_attributes(status: :skipped, reason: :sql_file)
  end

  it 'moves out of the .done season folders only (never results.backup, a dated copy or a working folder)' do
    back = mover(from_done: true)
    files = [write_file('results.backup', 'x.json'), write_file('results.done.2024', 'x.json'), write_file('results.new', 'x.json')]
    expect(files.map { |path| back.call(path, dir: File.join(data_dir, 'misc')).reason }).to all(eq(:not_cleanable))
  end

  it 'refuses the LT4 working copy, its .orig backups and the phase files by default' do
    paths = [write_json('results.new', 'm-lt4.json', {}), write_json('results.new', 'm-lt4-phase1.orig.json', {}),
             write_json('results.new', 'm-lt4-phase1.json', {})]
    expect(paths.map { |path| mover.to_backup(path).reason }).to eq(%i[lt4_working_copy backup_copy phase_file])
    expect(paths).to all(satisfy { |path| File.exist?(path) })
  end

  it 'moves the named protected names when allowed, never a phase file, into a folder with the given prefix' do
    lt4 = write_json('results.new', 'm-lt4.json', {})
    phase = write_json('results.new', 'm-lt4-phase1.json', {})
    allowed = mover(allowed_protected: %i[lt4_working_copy backup_copy], prefix: 'handover-')
    expect(allowed.to_backup(lt4)).to have_attributes(status: :moved, to: File.join(data_dir, 'results.backup/262/handover-20261209-101500/m-lt4.json'))
    expect(allowed.to_backup(phase)).to have_attributes(status: :skipped, reason: :phase_file)
  end

  it 'rejects an unknown protected name' do
    expect { mover(allowed_protected: %i[whatever]) }.to raise_error(ArgumentError, /whatever/)
  end
end
