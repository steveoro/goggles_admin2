# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Committers::SourceKind do
  let(:tmp_dir) { Dir.mktmpdir }

  after(:each) { FileUtils.rm_rf(tmp_dir) }

  def source_with(content)
    File.join(tmp_dir, 'source.json').tap { |path| File.write(path, content) }
  end

  describe '.pdf_profile?' do
    it "is true only for a source whose '_meta.source' is 'pdf_profile'", :aggregate_failures do
      expect(described_class.pdf_profile?(source_with(JSON.generate('_meta' => { 'source' => 'pdf_profile' })))).to be(true)
      expect(described_class.pdf_profile?(source_with(JSON.generate('_meta' => { 'source' => 'crawler' })))).to be(false)
      expect(described_class.pdf_profile?(source_with(JSON.generate('layoutType' => 4)))).to be(false)
    end

    it 'is false for a missing, blank or unreadable source', :aggregate_failures do
      expect(described_class.pdf_profile?(nil)).to be(false)
      expect(described_class.pdf_profile?(File.join(tmp_dir, 'missing.json'))).to be(false)
      expect(described_class.pdf_profile?(source_with('{ not json'))).to be(false)
      expect(described_class.pdf_profile?(source_with('[]'))).to be(false)
    end
  end
end
