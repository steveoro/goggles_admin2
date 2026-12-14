# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::Archive::Buttons do
  let(:data_root) { Pathname.new(Dir.mktmpdir('archive-buttons-')).realpath }
  let(:buttons) { described_class.new(data_root:) }

  after(:each) { FileUtils.rm_rf(data_root) }

  def write(relative)
    path = data_root.join(relative)
    FileUtils.mkdir_p(path.dirname)
    File.write(path, '')
  end

  it 'gives the direction, group and destination of a row, or nil' do
    %w[results.new/262/X.json results.new/262/X-lt4-phase1.json pdfs.done/262/R-res.pdf results.done/262/C.json].each { |relative| write(relative) }
    expect(buttons.for('results.new/262/X.json')).to have_attributes(direction: :archive, destination: 'results.done/262')
    expect(buttons.for('results.new/262/X.json').group.files.size).to eq(2)
    expect(buttons.for('pdfs.done/262/R-res.pdf')).to have_attributes(direction: :move_back, destination: 'pdfs/262')
    expect(buttons.for('results.new/262/X-lt4-phase1.json')).to be_nil
    expect(buttons.for('results.done/262/C.json')).to be_nil
    expect(buttons.for('misc/262/X.json')).to be_nil
  end

  it 'offers no Move back on an archived crawl file whose set a commit put in results.done' do
    %w[results.done/262/C.json results.done/262/C-lt4.json].each { |relative| write(relative) }
    folder = data_root.join('results.backup/262/archive-20261214-100000')
    FileUtils.mkdir_p(folder)
    File.write(folder.join('MOVES.txt'), "2026-12-14T10:00:00Z\tmoved\tresults.new/262/C.json -> results.done/262/C.json\n")
    expect(buttons.for('results.done/262/C.json')).to be_nil
  end

  it 'groups no results.done row without an Archive record (a large committed season stays fast)' do
    write('results.done/262/C.json')
    allow(Sources::Archive::Group).to receive(:for).and_call_original
    expect(buttons.for('results.done/262/C.json')).to be_nil
    expect(Sources::Archive::Group).not_to have_received(:for)
  end

  it 'offers Move back on a results set the Archive button put in results.done' do
    write('results.done/262/X.json')
    folder = data_root.join('results.backup/262/archive-20261214-100000')
    FileUtils.mkdir_p(folder)
    File.write(folder.join('MOVES.txt'), "2026-12-14T10:00:00Z\tmoved\tresults.new/262/X.json -> results.done/262/X.json\n")
    expect(buttons.for('results.done/262/X.json')).to have_attributes(direction: :move_back, destination: 'results.new/262')
  end
end
