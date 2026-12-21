# frozen_string_literal: true

require 'rails_helper'

# The trial of a candidate profile: the real reader and validation on the pages, summarised and scored; never raises.
RSpec.describe PdfResults::ProfileTrial do
  include PdfTsvFixtures

  let(:pages) { tsv_pages('calvino_p1', 'calvino_p7') }
  let(:fin) { PdfResults::ProfileRegistry.find('fin').to_h }

  it 'runs the reader with the profile on every page and summarises it' do
    trial = described_class.call(pages, fin)
    expect(trial).to have_attributes(valid?: true, error: nil, pages: 2, detected_pages: 2, anchors: 29, records: 29, rank_lines: 29, score: 100.0)
    summary = trial.to_h
    expect(summary).to include('valid' => true, 'records' => 29, 'results' => 29, 'errors' => 0, 'flags' => a_kind_of(Hash))
    expect(summary['coverage']).to include('overall' => 1.0)
    expect(summary['preview'].first.keys).to eq(%w[page event rank name year team timing laps swimmers])
    expect(summary['preview'].size).to be <= described_class::PREVIEW_LIMIT
  end

  it 'scores lower a profile that misses rows (fewer records than rank-like lines)' do
    hand = described_class.call(pages, fin)
    poorer = fin.merge('ignore' => fin['ignore'] + ['^1 '])
    trial = described_class.call(pages, poorer)
    expect(trial.records).to be < hand.records
    expect(trial.rank_lines).to eq(hand.rank_lines)
    expect(trial.score).to be < hand.score
  end

  # (0.20.52) the validation reads the candidate profile (its relay separator), not the registry one of the same id
  it 'validates with the candidate profile' do
    allow(PdfResults::Validation).to receive(:call).and_call_original
    described_class.call(pages, fin.merge('id' => 'fin_candidate'))
    expect(PdfResults::Validation).to have_received(:call).with(a_kind_of(PdfResults::Records::Document), profile: have_attributes(id: 'fin_candidate'))
  end

  it 'gives an invalid result naming the key path for a profile the schema refuses' do
    bad = fin.deep_merge('header' => { 'labels' => { 'POS' => { 'field' => 'rank', 'colour' => 'red' } } })
    trial = described_class.call(pages, bad)
    expect(trial).to have_attributes(valid?: false, score: 0.0, records: 0, rank_lines: 29, preview: [])
    expect(trial.error).to include('header.labels.POS.colour')
    expect(trial.to_h).to include('valid' => false, 'error' => trial.error)
  end

  it 'never raises: a reader error becomes an invalid result' do
    allow(PdfResults::RecordReader).to receive(:call).and_raise(RuntimeError, 'boom')
    expect(described_class.call(pages, fin)).to have_attributes(valid?: false, error: 'RuntimeError: boom')
  end
end
