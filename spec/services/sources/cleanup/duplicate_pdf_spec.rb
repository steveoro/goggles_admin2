# frozen_string_literal: true

require 'rails_helper'
require_relative 'cleanup_fixtures'

# Rule (e) of the clean-up: byte-identical result PDFs of 'pdfs/<season>' under different names (the crawler's drifting
# meeting names). Plan (dry run) and Apply, in a temporary data root.
RSpec.describe 'Sources::Cleanup :duplicate_pdf rule' do # rubocop:disable RSpec/DescribeClass
  include CleanupFixtures

  let(:data_dir) { File.realpath(Dir.mktmpdir('cleanup-dup-pdf-')) }
  let(:safety) { Sources::Cleanup::Safety.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle) }
  let(:plan) { Sources::Cleanup::Plan.new(season_id: 262, data_root: data_dir, safety:, db_index: db_index_linking) }
  let(:plain) { 'a-res.pdf' }
  let(:long_name) { 'a_2026-res.pdf' }
  let(:backup) { 'results.backup/262/cleanup-<timestamp>' }

  def moved_names = plan.move_items.map { |item| File.basename(item.path) }
  def listed_names = plan.list_items.map { |item| File.basename(item.path) }

  before(:each) do
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
    Sources::Cleanup::ApplyLock.lock_dir = File.join(data_dir, '..', "#{File.basename(data_dir)}-locks")
    allow(SeasonBoard::Snapshot).to receive(:invalidate!)
    allow(SeasonBoard::Notifier).to receive(:ping)
  end

  after(:each) do
    FileUtils.rm_rf([data_dir, Sources::Cleanup::ApplyLock.lock_dir])
    Sources::Cleanup::ApplyLock.lock_dir = nil
    FileUtils.rm_f(SeasonBoard::ActivityLog.default_path)
  end

  describe 'the dry run' do
    it 'keeps one of two identical PDFs (the oldest) and moves the other, listing the one kept as a result PDF' do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      old_file('pdfs', long_name, '%PDF same')
      old_file('pdfs', 'b-res.pdf', '%PDF other')

      expect(plan.move_items.size).to eq(1)
      expect(plan.move_items.first).to have_attributes(action: :move, rule: :duplicate_pdf, relative: "pdfs/262/#{long_name}", keep: plain,
                                                       destination: "#{backup}/pdfs/#{long_name}", companions: [])
      expect(listed_names).to contain_exactly(plain, 'b-res.pdf')
      expect(plan.list_items.map(&:rule).uniq).to eq([:result_pdf])
      expect(plan).to be_applicable
    end

    it 'finds nothing for a single PDF, or for PDFs of the same size with different content' do
      old_file('pdfs', plain, '%PDF aaa')
      old_file('pdfs', 'b-res.pdf', '%PDF bbb')
      expect(plan.move_items).to be_empty
      expect(listed_names).to contain_exactly(plain, 'b-res.pdf')
    end

    it 'keeps the copy with scan state before any other' do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      scanned = old_file('pdfs', long_name, '%PDF same')
      PdfResults::ScanState.queue!(scanned)
      PdfResults::ScanState.finish!(scanned, instance_double(PdfResults::ScanRunner::Result, checked_formats: [], page_count: 1, last_index: 1,
                                                                                             result_format_type: nil, last_valid_scan: {},
                                                                                             json_path: nil, log_path: nil, txt_path: nil, season_id: 262))
      expect(moved_names).to eq([plain])
    ensure
      Ops::Snapshot.where(key: PdfResults::ScanState.key(scanned)).delete_all if scanned
    end

    it 'keeps the copy with a sibling TXT, then the one with a JSON in results.new, then the one the ledger names, then the oldest' do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      old_file('pdfs', long_name, '%PDF same')
      old_file('pdfs', 'a_2026-res.txt', 'text')
      expect(moved_names).to eq([plain])

      FileUtils.rm(File.join(data_dir, 'pdfs/262/a_2026-res.txt'))
      old_file('results.new', 'a_2026-res.json', '{}')
      expect(described_class_plan.move_items.map { |item| File.basename(item.path) }).to eq([plain])

      FileUtils.rm(File.join(data_dir, 'results.new/262/a_2026-res.json'))
      File.write(File.join(data_dir, 'pdfs/262/downloads.json'), JSON.generate('version' => 1, 'files' => { long_name => { 'aliases' => [] } }))
      expect(described_class_plan.move_items.map { |item| File.basename(item.path) }).to eq([plain])

      FileUtils.rm(File.join(data_dir, 'pdfs/262/downloads.json'))
      expect(described_class_plan.move_items.map { |item| File.basename(item.path) }).to eq([long_name])
    end

    it 'moves the TXT and LOG siblings of the duplicate along, and never lists downloads.json' do
      keep = age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      old_file('pdfs', long_name, '%PDF same')
      old_file('pdfs', 'a_2026-res.txt', 'text')
      old_file('pdfs', 'a_2026-res.log', 'log')
      old_file('pdfs', 'downloads.json', '{"version":1,"files":{}}')
      PdfResults::ScanState.queue!(keep)
      expect(plan.move_items.first.companions).to contain_exactly('pdfs/262/a_2026-res.txt', 'pdfs/262/a_2026-res.log')
      expect(plan.items.map(&:relative) + plan.refusals.map(&:relative)).not_to include('pdfs/262/downloads.json')
    ensure
      Ops::Snapshot.where(key: PdfResults::ScanState.key(keep)).delete_all if keep
    end

    it 'keeps in place (listed, with the reason) a duplicate changed less than 10 minutes ago' do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      write_file('pdfs', long_name, '%PDF same')
      expect(plan.move_items).to be_empty
      expect(plan.refusals.map { |refusal| [refusal.rule, refusal.reason, File.basename(refusal.path)] }).to eq([[:duplicate_pdf, :too_recent, long_name]])
      expect(listed_names).to contain_exactly(plain, long_name)
    end
  end

  describe 'the apply' do
    def apply(with_plan = plan)
      Sources::Cleanup::Apply.new(season_id: 262, digest: with_plan.digest, data_root: data_dir, plan: with_plan,
                                  now: Time.utc(2026, 12, 5, 10, 0, 0), safety_options: { crawler_status: crawler_idle }).call
    end

    it 'moves the duplicate and its siblings to <run folder>/pdfs, nothing else, and folds the name into the ledger as an alias' do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      old_file('pdfs', long_name, '%PDF same')
      old_file('pdfs', 'a_2026-res.txt', 'text')
      old_file('pdfs', 'a-res.txt', 'text') # (both copies have a TXT: the older PDF stays)
      ledger = { 'version' => 1, 'files' => { plain => { 'sha256' => 'x', 'aliases' => [] }, long_name => { 'sha256' => 'x', 'aliases' => ['z.pdf'] } } }
      File.write(File.join(data_dir, 'pdfs/262/downloads.json'), JSON.generate(ledger))
      before = tree
      folder = 'results.backup/262/cleanup-20261205-100000'

      result = apply
      expect(result).to be_done
      expect(result.moved.size).to eq(2)
      expect_only_moves(before.except('pdfs/262/downloads.json'), tree.except('pdfs/262/downloads.json'),
                        "pdfs/262/#{long_name}" => "#{folder}/pdfs/#{long_name}", 'pdfs/262/a_2026-res.txt' => "#{folder}/pdfs/a_2026-res.txt")
      files = JSON.parse(File.read(File.join(data_dir, 'pdfs/262/downloads.json')))['files']
      expect(files.keys).to eq([plain])
      expect(files[plain]['aliases']).to contain_exactly('z.pdf', long_name)
    end

    it 'applies without a ledger and leaves a corrupt one untouched' do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      old_file('pdfs', long_name, '%PDF same')
      old_file('pdfs', 'downloads.json', '{ broken')
      expect(apply).to be_done
      expect(File.read(File.join(data_dir, 'pdfs/262/downloads.json'))).to eq('{ broken')
      expect(File).to exist(File.join(data_dir, 'pdfs/262', plain))
    end
  end

  def described_class_plan
    fresh_safety = Sources::Cleanup::Safety.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle)
    Sources::Cleanup::Plan.new(season_id: 262, data_root: data_dir, safety: fresh_safety, db_index: db_index_linking)
  end
end
