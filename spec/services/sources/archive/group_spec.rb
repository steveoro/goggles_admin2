# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::Archive::Group do
  let(:data_root) { Pathname.new(Dir.mktmpdir('archive-group-')).realpath }

  after(:each) { FileUtils.rm_rf(data_root) }

  def write(relative, content = '')
    path = data_root.join(relative)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, content)
    path
  end

  def names(group) = group.files.map { |relative| File.basename(relative) }

  it 'groups a results set on its exact base (X and X-res stay apart)' do
    %w[X.json X-lt4.json X-lt4-phase1.json X-lt4-phase5.json X-lt4.orig.json X-lt4.orig-2.json X-lt4-phase5.orig.json X-lt4.log
       X-res-lt4.json X-res-lt4.log X-resto.json].each { |name| write("results.new/262/#{name}") }
    group = described_class.for('results.new/262/X.json', data_root:)
    expect(group).to have_attributes(kind: :results_set, base: 'X', main: 'results.new/262/X.json')
    expect(names(group)).to eq(%w[X.json X-lt4-phase1.json X-lt4-phase5.json X-lt4-phase5.orig.json X-lt4.json X-lt4.log
                                  X-lt4.orig-2.json X-lt4.orig.json])
    expect(names(described_class.for('results.new/262/X-lt4.json', data_root:)).first).to eq('X-lt4.json')
    expect(names(described_class.for('results.new/262/X-res-lt4.json', data_root:))).to eq(%w[X-res-lt4.json X-res-lt4.log])
    expect(names(described_class.for('results.new/262/X-resto.json', data_root:))).to eq(%w[X-resto.json])
  end

  it 'keeps FIN names with degrees, carets, commas, brackets and spaces whole' do
    base = '2026-10-31-1^_UNION_WATER_CUP_(Halloween_Edition)_-_3°_TROFEO, master'
    %W[#{base}.json #{base}-lt4.json #{base}-lt4.log #{base}-res-lt4.json].each { |name| write("results.new/262/#{name}") }
    expect(names(described_class.for("results.new/262/#{base}.json", data_root:))).to eq(%W[#{base}.json #{base}-lt4.json #{base}-lt4.log])
  end

  it 'offers no group for a phase file, a backup or a log of an active set, an SQL script or the PDF ledger' do
    %w[results.new/262/X.json results.new/262/X-lt4-phase1.json results.new/262/X-lt4.log results.new/262/0001-X-lt4.sql
       pdfs/262/downloads.json].each { |relative| write(relative) }
    %w[results.new/262/X-lt4-phase1.json results.new/262/X-lt4.log results.new/262/0001-X-lt4.sql pdfs/262/downloads.json]
      .each { |relative| expect(described_class.for(relative, data_root:)).to be_nil }
  end

  it 'treats a backup or log whose set is in results.done (none left in results.new) as a leftover, alone' do
    %w[results.done/262/Y-lt4.json results.new/262/Y-lt4.log results.new/262/Y-lt4.orig.json].each { |relative| write(relative) }
    expect(described_class.for('results.new/262/Y-lt4.log', data_root:))
      .to have_attributes(kind: :leftover, base: 'Y', main: 'results.new/262/Y-lt4.log', files: ['results.new/262/Y-lt4.log'])
    expect(described_class.for('results.new/262/Y-lt4.orig.json', data_root:)).to have_attributes(kind: :leftover)
    write('results.new/262/Y-lt4.json') # (a re-import made the set active again)
    expect(described_class.for('results.new/262/Y-lt4.log', data_root:)).to be_nil
  end

  it 'offers no group for a backup or log without a set anywhere' do
    write('results.new/262/Z-lt4.log')
    expect(described_class.for('results.new/262/Z-lt4.log', data_root:)).to be_nil
  end

  it 'groups a whole set in results.done on its source only' do
    %w[results.done/262/C.json results.done/262/C-lt4.json results.done/262/C-lt4-phase2.json results.done/262/C-lt4.log].each { |relative| write(relative) }
    expect(names(described_class.for('results.done/262/C.json', data_root:))).to eq(%w[C.json C-lt4-phase2.json C-lt4.json C-lt4.log])
    expect(described_class.for('results.done/262/C-lt4.log', data_root:)).to be_nil
  end

  it 'groups a manifest with its TXT, a result PDF with its TXT / LOG siblings, a calendar CSV alone, also in .done' do
    %w[manifests/262/manifest-M°.pdf manifests/262/manifest-M°.txt pdfs.done/262/R-res.pdf pdfs.done/262/R-res.txt
       pdfs.done/262/R-res.log calendar.new/262/20261108-262-2-FIN-calendar.csv].each { |relative| write(relative) }
    expect(described_class.for('manifests/262/manifest-M°.pdf', data_root:)).to have_attributes(kind: :manifest, base: nil)
    expect(names(described_class.for('manifests/262/manifest-M°.pdf', data_root:))).to eq(%w[manifest-M°.pdf manifest-M°.txt])
    expect(described_class.for('pdfs.done/262/R-res.pdf', data_root:)).to have_attributes(kind: :result_pdf)
    expect(names(described_class.for('pdfs.done/262/R-res.pdf', data_root:))).to eq(%w[R-res.pdf R-res.log R-res.txt])
    expect(described_class.for('calendar.new/262/20261108-262-2-FIN-calendar.csv', data_root:).kind).to eq(:calendar)
    expect(described_class.for('manifests/262/manifest-M°.txt', data_root:)).to be_nil
    expect(described_class.for('pdfs.done/262/R-res.txt', data_root:)).to be_nil
  end

  it 'groups the scan log named up to the first dot with its PDF' do
    %w[pdfs/262/2026-11-01-17°_Memorial_F._Calvino-res.pdf pdfs/262/2026-11-01-17°_Memorial_F.log].each { |relative| write(relative) }
    expect(names(described_class.for('pdfs/262/2026-11-01-17°_Memorial_F._Calvino-res.pdf', data_root:)))
      .to eq(%w[2026-11-01-17°_Memorial_F._Calvino-res.pdf 2026-11-01-17°_Memorial_F.log])
  end

  it 'lists each folder once with a shared cache (one Files tab page)' do
    write('results.new/262/X.json')
    cache = {}
    expect(names(described_class.for('results.new/262/X.json', data_root:, cache:))).to eq(%w[X.json])
    write('results.new/262/X-lt4.json')
    expect(names(described_class.for('results.new/262/X.json', data_root:, cache:))).to eq(%w[X.json])
    expect(names(described_class.for('results.new/262/X.json', data_root:))).to eq(%w[X.json X-lt4.json])
  end

  it 'offers no group outside the paired season folders or for a missing file' do
    write('misc/262/X.json')
    expect(described_class.for('misc/262/X.json', data_root:)).to be_nil
    expect(described_class.for('results.new/262/missing.json', data_root:)).to be_nil
  end
end
