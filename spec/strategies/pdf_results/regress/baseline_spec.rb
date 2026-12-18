# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe PdfResults::Regress::Baseline, type: :strategy do
  let(:root) { Dir.mktmpdir('pdf-regress-baseline-') }
  let(:baseline) { described_class.new(root:) }

  after(:each) { FileUtils.rm_rf(root) }

  it "keeps one file per season, 'tmp/pdf_regress/<season>.json' by default" do
    expect(described_class.new.path(242)).to eq(Rails.root.join('tmp/pdf_regress/242.json'))
    expect(baseline.path(262)).to eq(Pathname.new(root).join('262.json'))
  end

  it 'writes and reads the summaries of a season, with the time and the version', :aggregate_failures do
    expect(baseline.exist?(242)).to be(false)
    baseline.write(242, { 'a.pdf' => { 'status' => 'ok', 'rows' => [] } })
    expect(baseline.exist?(242)).to be(true)
    stored = baseline.read(242)
    expect(stored['pdfs']).to eq('a.pdf' => { 'status' => 'ok', 'rows' => [] })
    expect(stored['version']).to eq(Version::SEMANTIC)
    expect(Time.iso8601(stored['saved_at'])).to be_within(60).of(Time.now.utc)
  end

  it 'keeps the previous file when a write is interrupted, leaving no temporary file' do
    baseline.write(242, { 'a.pdf' => {} })
    allow(File).to receive(:rename).and_raise(Interrupt)
    expect { baseline.write(242, { 'b.pdf' => {} }) }.to raise_error(Interrupt)
    expect(baseline.read(242)['pdfs'].keys).to eq(['a.pdf'])
    expect(Dir.children(root)).to eq(['242.json'])
  end
end
