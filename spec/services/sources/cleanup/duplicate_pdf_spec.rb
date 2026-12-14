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

    it "keeps the crawler's archived map when it records the alias (0.20.18)" do
      age!(old_file('pdfs', plain, '%PDF same'), 3.hours.ago)
      old_file('pdfs', long_name, '%PDF same')
      archived = { 'x-res.pdf' => { 'sha256' => 'abc', 'size' => 3, 'mtimeMs' => 1.5, 'aliases' => [] } }
      old_file('pdfs', 'downloads.json', JSON.generate('version' => 1, 'files' => {}, 'archived' => archived))
      expect(apply).to be_done
      expect(JSON.parse(File.read(File.join(data_dir, 'pdfs/262/downloads.json')))['archived']).to eq(archived)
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

  describe 'the rules of 0.20.18: committed and archived result PDFs' do
    def item_for(name) = plan.items.find { |item| File.basename(item.path) == name }
    def refusal_for(name) = plan.refusals.find { |refusal| File.basename(refusal.path) == name }

    # The committed extraction of a PDF whose content was +pdf_content+ (nil: no hash recorded).
    def committed_lt4(name, pdf_content)
      meta = pdf_content ? { 'source' => 'pdf_profile', 'pdf_sha256' => Digest::SHA256.hexdigest(pdf_content) } : {}
      old_json('results.done', name, lt4_hash(results: true).merge('_meta' => meta))
    end

    it 'keeps listed a committed PDF republished with other content under its name (it may carry corrections)' do
      old_file('pdfs', 'fixed-res.pdf', '%PDF corrected')
      committed_lt4('fixed-res-lt4.json', '%PDF first')
      expect(item_for('fixed-res.pdf')).to have_attributes(rule: :result_pdf, action: :list_only)
    end

    it 'keeps listed a committed PDF whose extraction recorded no PDF hash' do
      old_file('pdfs', 'old-res.pdf', '%PDF 1')
      committed_lt4('old-res-lt4.json', nil)
      expect(item_for('old-res.pdf')).to have_attributes(rule: :result_pdf, action: :list_only)
    end

    it 'archives the PDF of a committed extraction with its siblings, and keeps one whose extraction is still in results.new' do
      old_file('pdfs', 'done-res.pdf', '%PDF 1')
      old_file('pdfs', 'done-res.txt', 'txt')
      committed_lt4('done-res-lt4.json', '%PDF 1')
      old_file('pdfs', 'open-res.pdf', '%PDF 2')
      committed_lt4('open-res-lt4.json', '%PDF 2')
      old_json('results.new', 'open-res-lt4.json', lt4_hash(results: true))
      expect(item_for('done-res.pdf')).to have_attributes(rule: :committed_pdf, action: :archive, destination: 'pdfs.done/262/done-res.pdf',
                                                          companions: ['pdfs/262/done-res.txt'])
      expect(item_for('open-res.pdf')).to have_attributes(rule: :result_pdf, action: :list_only)
    end

    it 'sends a committed PDF identical to its archived copy to the duplicates folder, and keeps a different one' do
      old_file('pdfs', 'same-res.pdf', '%PDF 1')
      old_file('pdfs.done', 'same-res.pdf', '%PDF 1')
      committed_lt4('same-res-lt4.json', '%PDF 1')
      old_file('pdfs', 'diff-res.pdf', '%PDF 2')
      old_file('pdfs.done', 'diff-res.pdf', '%PDF 3')
      committed_lt4('diff-res-lt4.json', '%PDF 2')
      expect(item_for('same-res.pdf')).to have_attributes(rule: :committed_pdf, duplicate: true,
                                                          destination: "#{backup}/duplicates/pdfs/same-res.pdf")
      expect(refusal_for('diff-res.pdf')).to have_attributes(rule: :committed_pdf, reason: :name_collision)
    end

    it 'moves a PDF identical to an archived one (other name) to the backup folder' do
      old_file('pdfs', 'old_name-res.pdf', '%PDF same')
      old_file('pdfs', 'old_name-res.log', 'log')
      old_file('pdfs.done', 'new_name-res.pdf', '%PDF same')
      expect(item_for('old_name-res.pdf')).to have_attributes(rule: :duplicate_archived_pdf, action: :move, keep: 'pdfs.done/262/new_name-res.pdf',
                                                              destination: "#{backup}/pdfs/old_name-res.pdf", companions: ['pdfs/262/old_name-res.log'])
    end

    it 'keeps a committed PDF while it is being scanned' do
      old_file('pdfs', 'done-res.pdf', '%PDF 1')
      committed_lt4('done-res-lt4.json', '%PDF 1')
      pending = instance_double(PdfResults::ScanState, pending?: true)
      allow(PdfResults::ScanState).to receive(:read) { |path| pending if File.basename(path.to_s) == 'done-res.pdf' }
      expect(refusal_for('done-res.pdf')).to have_attributes(rule: :committed_pdf, reason: :busy_activity)
    end

    it 'applies both: the committed PDF and its TXT to pdfs.done, the copy to the backup folder, the ledger untouched' do
      old_file('pdfs', 'done-res.pdf', '%PDF 1')
      old_file('pdfs', 'done-res.txt', 'txt')
      committed_lt4('done-res-lt4.json', '%PDF 1')
      old_file('pdfs', 'old_name-res.pdf', '%PDF same')
      old_file('pdfs.done', 'new_name-res.pdf', '%PDF same')
      old_file('pdfs', 'downloads.json', '{"files":{}}')
      result = Sources::Cleanup::Apply.new(season_id: 262, digest: plan.digest, data_root: data_dir, plan:,
                                           safety_options: { crawler_status: crawler_idle }).call
      expect(result).to be_done
      expect(%w[pdfs.done/262/done-res.pdf pdfs.done/262/done-res.txt].map { |file| File.join(data_dir, file) }).to all(satisfy { |path| File.exist?(path) })
      expect(Dir.glob(File.join(data_dir, 'results.backup/262/cleanup-*/pdfs/old_name-res.pdf'))).to be_present
      expect(File.read(File.join(data_dir, 'pdfs/262/downloads.json'))).to eq('{"files":{}}')
      expect(Ops::Event.where(kind: 'sources.cleanup_applied').last.data['pdfs_done']).to eq(2) # (files: the PDF and its TXT)
    end
  end

  def described_class_plan
    fresh_safety = Sources::Cleanup::Safety.new(season_id: 262, data_root: data_dir, crawler_status: crawler_idle)
    Sources::Cleanup::Plan.new(season_id: 262, data_root: data_dir, safety: fresh_safety, db_index: db_index_linking)
  end
end
