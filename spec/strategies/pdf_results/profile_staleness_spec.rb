# frozen_string_literal: true

require 'rails_helper'

# Layout profiles are stubbed (never read nor edited): 'fin' is at version 3.
RSpec.describe PdfResults::ProfileStaleness do
  let(:root) { Dir.mktmpdir('profile-staleness') }
  let(:season_id) { 262 }

  before(:each) do
    allow(PdfResults::ProfileRegistry).to receive(:find).and_return(nil)
    allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_return(instance_double(PdfResults::Profile, id: 'fin', version: 3))
  end

  after(:each) { FileUtils.rm_rf(root) }

  def meta(**overrides)
    { 'warnings' => [], 'source' => 'pdf_profile', 'writer_version' => 2, 'profile' => 'fin', 'profile_version' => 2,
      'pdf_sha256' => 'abc', 'generated_at' => '2026-12-01T10:00:00Z' }.merge(overrides.transform_keys(&:to_s)).compact
  end

  # Writes an LT4 named like an extraction output (and its PDF) under +folder+; returns its path.
  def write_lt4(base, meta_hash, folder: 'results.new', pretty: true, warnings: 0)
    payload = { 'layoutType' => 4, 'name' => base, 'events' => [{ 'eventCode' => '100SL', 'results' => [] }],
                '_meta' => meta_hash.merge('warnings' => Array.new(warnings) { |index| "warning #{index}: #{'x' * 80}" }) }
    path = File.join(root, folder, season_id.to_s, "#{base}-lt4.json")
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, pretty ? JSON.pretty_generate(payload) : JSON.generate(payload))
    pdf = File.join(root, 'pdfs', season_id.to_s, "#{base}.pdf")
    FileUtils.mkdir_p(File.dirname(pdf))
    File.write(pdf, '%PDF-1.4')
    path
  end

  describe '.outdated?' do
    it 'is true for an extraction by an older version of its profile' do
      expect(described_class.outdated?(meta)).to be(true)
    end

    it 'is false for the current version' do
      expect(described_class.outdated?(meta(profile_version: 3))).to be(false)
    end

    it 'is false for a source not written by the profile engine' do
      expect(described_class.outdated?(meta(source: 'crawler'))).to be(false)
    end

    it 'is false without a recorded profile version' do
      expect(described_class.outdated?(meta(profile_version: nil))).to be(false)
    end

    it 'is false for a profile that no longer exists' do
      expect(described_class.outdated?(meta(profile: 'gone'))).to be(false)
    end

    it 'is false for anything but a Hash' do
      expect(described_class.outdated?(nil)).to be(false)
    end
  end

  describe 'robustness' do
    it 'reads the current versions from disk (ProfileRegistry.current)' do
      allow(PdfResults::ProfileRegistry).to receive(:current).and_return(PdfResults::ProfileRegistry)
      described_class.outdated?(meta)
      expect(PdfResults::ProfileRegistry).to have_received(:current)
    end

    it 'counts nothing as outdated while a profile file cannot be loaded' do
      allow(PdfResults::ProfileRegistry).to receive(:find).with('fin').and_raise(PdfResults::Profile::Invalid, 'bad yaml')
      expect(described_class.outdated?(meta)).to be(false)
    end

    it 'never parses a source whose tail names no profile extraction (a crawled LT4)' do
      path = File.join(root, 'results.new', season_id.to_s, 'crawled-lt4.json')
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, JSON.pretty_generate('layoutType' => 4, 'events' => Array.new(300) { |index| { 'eventCode' => "e#{index}", 'results' => [] } }))
      allow(JSON).to receive(:parse).and_call_original
      expect(described_class.meta_of(path)).to be_nil
      expect(JSON).not_to have_received(:parse)
    end

    it 'is nil for a profile source whose root is not an object' do
      path = File.join(root, 'odd-lt4.json')
      File.write(path, '["pdf_profile"]')
      expect(described_class.meta_of(path)).to be_nil
    end
  end

  describe '.meta_of' do
    it 'reads the profile of a pretty-printed LT4, past a long warnings list' do
      path = write_lt4('2026-11-01-Trofeo-res', meta, warnings: 200)
      expect(described_class.meta_of(path)).to include('source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => 2)
    end

    it 'reads the profile of a compact LT4' do
      path = write_lt4('2026-11-01-Trofeo-res', meta(profile_version: 3), pretty: false)
      expect(described_class.meta_of(path)).to include('profile' => 'fin', 'profile_version' => 3)
    end

    it 'is nil for a missing file' do
      expect(described_class.meta_of(File.join(root, 'nope-lt4.json'))).to be_nil
    end
  end

  describe '.entry_for' do
    it 'describes an outdated extraction' do
      path = write_lt4('2026-11-01-Trofeo-res', meta)
      expect(described_class.entry_for(path)).to have_attributes(lt4_path: path, profile: 'fin', from_version: 2, to_version: 3,
                                                                 pdf_path: File.join(root, 'pdfs', season_id.to_s, '2026-11-01-Trofeo-res.pdf'))
    end

    it 'is nil for a current one' do
      expect(described_class.entry_for(write_lt4('2026-11-01-Trofeo-res', meta(profile_version: 3)))).to be_nil
    end
  end

  describe '.outdated_in' do
    it 'lists the outdated extractions of results.new only' do
      outdated = write_lt4('2026-11-01-Trofeo-res', meta)
      write_lt4('2026-11-08-Meeting-res', meta(profile_version: 3))
      write_lt4('2026-10-01-Committed-res', meta, folder: 'results.done')
      entries = described_class.outdated_in(data_root: root, season_id:)
      expect(entries.map(&:lt4_path)).to eq([outdated])
    end

    it 'is empty without a season folder' do
      expect(described_class.outdated_in(data_root: root, season_id: 999)).to eq([])
    end
  end
end
