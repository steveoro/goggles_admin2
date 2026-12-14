# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Sources::Archive::Journal do
  let(:data_root) { Pathname.new(Dir.mktmpdir('archive-journal-')).realpath }

  after(:each) { FileUtils.rm_rf(data_root) }

  def journal_line(folder, time, status, move)
    path = data_root.join('results.backup/262', folder, 'MOVES.txt')
    FileUtils.mkdir_p(path.dirname)
    File.open(path, 'a') { |file| file.write("#{[time, status, move].join("\t")}\n") }
  end

  def journal = described_class.new(data_root:, season_id: 262)

  it 'says whether the latest record of a results.done file is an Archive into it' do
    journal_line('archive-20261214-100000', '2026-12-14T10:00:00Z', 'moved', 'results.new/262/X.json -> results.done/262/X.json')
    expect(journal.archived_by_button?('results.done/262/X.json')).to be(true)
    journal_line('moveback-20261214-110000', '2026-12-14T11:00:00Z', 'moved', 'results.done/262/X.json -> results.new/262/X.json')
    expect(journal.archived_by_button?('results.done/262/X.json')).to be(false)
    journal_line('archive-20261214-120000', '2026-12-14T12:00:00Z', 'moved', 'results.new/262/X.json -> results.done/262/X.json')
    expect(journal.archived_by_button?('results.done/262/X.json')).to be(true)
    expect(journal.archived_by_button?('results.done/262/Z.json')).to be(false)
  end

  it 'orders two runs of the same second by their journal writes' do
    journal_line('archive-20261214-100000', '2026-12-14T10:00:00Z', 'moved', 'results.new/262/X.json -> results.done/262/X.json')
    path = data_root.join('results.backup/262/archive-20261214-100000/MOVES.txt')
    File.utime(Time.now - 1, Time.now - 1, path) # rubocop:disable Rails/TimeZone
    journal_line('moveback-20261214-100000', '2026-12-14T10:00:00Z', 'moved', 'results.done/262/X.json -> results.new/262/X.json')
    expect(journal.archived_by_button?('results.done/262/X.json')).to be(false)
  end

  it 'ignores the moves of the clean-up and handover runs, and a missing backup folder' do
    journal_line('cleanup-20261214-100000', '2026-12-14T10:00:00Z', 'moved', 'results.new/262/X.json -> results.done/262/X.json')
    expect(journal.archived_by_button?('results.done/262/X.json')).to be(false)
    expect(described_class.new(data_root:, season_id: 999).archived_by_button?('results.done/999/X.json')).to be(false)
  end

  it 'does not count a duplicate sent to the backup folder as an Archive into results.done' do
    journal_line('archive-20261214-100000', '2026-12-14T10:00:00Z', 'duplicate',
                 'results.new/262/X.json -> results.backup/262/archive-20261214-100000/duplicates/results.new/X.json')
    expect(journal.archived_by_button?('results.done/262/X.json')).to be(false)
  end
end
