# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Geometry::Line, type: :strategy do
  subject(:line) do
    tsv = Rails.root.join('spec/fixtures/pdf_results/tsv/lazio_p6.tsv').read
    PdfResults::Geometry::LineBuilder.call(PdfResults::Geometry::WordSource.parse_tsv(tsv).flatten)[3]
  end

  it 'exposes the page, the text joined by one space, the vertical centre and the extent' do
    expect(line.page).to eq(6)
    expect(line.text).to eq("1 CALO' Manuel ITA")
    expect(line.center_y).to be_within(0.01).of(106.98)
    expect(line.left).to be_within(0.01).of(26.52)
    expect(line.right).to be_within(0.01).of(198.33)
  end

  it 'sorts its words by left whatever the order given' do
    shuffled = described_class.new(page: 6, words: line.words.reverse)
    expect(shuffled.words).to eq(line.words)
    expect(shuffled).to eq(line)
  end
end
