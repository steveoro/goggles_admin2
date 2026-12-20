# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe PdfResults::RakeArgs do
  describe '.limit' do
    it 'reads positive digits as the limit' do
      expect(described_class.limit('5', default: 30)).to eq(5)
    end

    it "reads 'all' as no limit" do
      expect(described_class.limit('all', default: 30)).to be_nil
    end

    it 'gives the default when blank' do
      expect(described_class.limit(nil, default: 30)).to eq(30)
      expect(described_class.limit(' ', default: 10)).to eq(10)
    end

    it 'refuses a negative, a zero or a word, naming the value' do
      %w[-1 0 x 5x].each do |text|
        expect { described_class.limit(text, default: 30) }.to raise_error(ArgumentError, /limit=#{Regexp.escape(text)}/)
      end
    end
  end

  describe '.out_path' do
    it 'gives nil when blank' do
      expect(described_class.out_path('')).to be_nil
    end

    it 'gives the expanded path when its folder exists' do
      Dir.mktmpdir('rake-args') do |dir|
        expect(described_class.out_path(File.join(dir, 'report.json'))).to eq(File.join(dir, 'report.json'))
      end
    end

    it 'refuses a file whose folder does not exist, naming it' do
      Dir.mktmpdir('rake-args') do |dir|
        missing = File.join(dir, 'none', 'report.json')
        expect { described_class.out_path(missing) }.to raise_error(ArgumentError, /out=.*none/)
      end
    end
  end
end
