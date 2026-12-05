# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Geometry::Word, type: :strategy do
  def word(text, left: 31.19, top: 171.99, width: 5.0, height: 8.32)
    described_class.new(page: 1, left:, top:, width:, height:, text:)
  end

  describe 'geometry helpers' do
    subject(:name_word) { word('GUARDASCIONE', left: 48.36, top: 177.05, width: 63.14, height: 8.15) }

    it 'computes right, bottom and the centres' do
      expect(name_word.right).to be_within(0.001).of(111.5)
      expect(name_word.bottom).to be_within(0.001).of(185.2)
      expect(name_word.center_x).to be_within(0.001).of(79.93)
      expect(name_word.center_y).to be_within(0.001).of(181.125)
    end

    it 'measures the horizontal overlap with a span, never negative' do
      expect(name_word.overlap(52.0, 124.8)).to be_within(0.001).of(59.5)
      expect(name_word.overlap(187.0, 207.8)).to eq(0.0)
    end
  end

  describe '#rotated?' do
    # Box sizes as pdftotext gives them on Belluno p1 (Niagara margin text) and on the other fixtures.
    it 'is true for the words of the vertical margin text' do
      expect(word('Generato', left: 21.2, width: 5.55, height: 25.01)).to be_rotated
      expect(word('(www.siteland.it)', left: 21.2, width: 5.55, height: 44.0)).to be_rotated
    end

    it 'is false for narrow upright tokens, though taller than 1.8 times their width' do
      expect(word('-', width: 2.66, height: 7.40)).not_to be_rotated
      expect(word('1', width: 4.54, height: 9.11)).not_to be_rotated
      expect(word('Il', width: 3.59, height: 8.15)).not_to be_rotated
      expect(word('II', width: 6.95, height: 13.96)).not_to be_rotated
    end

    it 'is false for an ordinary word' do
      expect(word('MATTIA', width: 34.0, height: 7.4)).not_to be_rotated
    end
  end
end
