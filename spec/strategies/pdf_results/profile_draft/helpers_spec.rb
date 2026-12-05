# frozen_string_literal: true

require 'rails_helper'

# The small helpers of the deterministic draft: the label dictionary, the regexp builders, the packed lap tokens and
# the schema fit.
RSpec.describe 'PdfResults::ProfileDraft helpers' do # rubocop:disable RSpec/DescribeClass
  describe PdfResults::ProfileDraft::Dictionary do
    it 'maps the printed synonyms to fields, ignoring case, blanks and typographic apostrophes' do
      expect(described_class.label('Cognome e nome')).to eq([:name, :left])
      expect(described_class.label('SOCIETA’')).to eq([:team, :left])
      expect(described_class.label('Cl.')).to eq([:rank])
      expect(described_class.label('Frazionista')).to eq([:name, :left, true])
      expect(described_class.label('Colour')).to be_nil
    end
  end

  describe PdfResults::ProfileDraft::Patterns do
    it 'escapes the metacharacters only, masks the numbers and anchors whole lines' do
      expect(described_class.escape('a.b (c) d')).to eq('a\.b \(c\) d')
      expect(described_class.line('Page 12 of 30')).to eq('^Page \d+ of \d+$')
      expect(described_class.prefix('Software -- "DBMEETING" -- by F.B. Società X')).to eq('^Software -- "DBMEETING" --')
      expect(described_class.key('Foglio n. 9')).to eq(described_class.key('Foglio n. 12'))
    end

    it 'shapes category codes printed in one form, nil for mixed shapes' do
      expect(described_class.shape(['M 20', 'M 25', 'U 25'])).to eq('[MU] ?\d{2}')
      expect(Regexp.new(described_class.shape(%w[M25 M30 A20]))).to match('M35')
    end
  end

  describe PdfResults::ProfileDraft::LapTokens do
    it 'reads the packed lap words of DBMEETING into a token regexp with the len, timing and delta groups' do
      samples = %w[-50m00.35.21(35,21) -100m01.15.40(40,19) -150m01.56.02(40,62)] * 4
      source = described_class.source(samples)
      expect(source).to include('(?<len>', '(?<timing>', '(?<delta>')
      expect(Regexp.new(source).match('-200m02.36.90(40,88)')[:len]).to eq('200')
      expect(described_class.source(%w[ITA 1980 Team])).to be_nil
    end
  end

  describe PdfResults::ProfileDraft::SchemaFit do
    it 'drops the keys, fields and enum values the schema refuses, listing their paths' do
      dropped = []
      fitted = described_class.call({ 'id' => 'x', 'colour' => 'red', 'header' => { 'labels' => { 'POS' => { 'field' => 'rank' }, 'X' => { 'field' => 'shoe' } } },
                                      'defaults' => { 'gender' => 'guess' } }, dropped)
      expect(fitted).to eq('id' => 'x', 'header' => { 'labels' => { 'POS' => { 'field' => 'rank' } } })
      expect(dropped).to include('colour', 'defaults.gender')
    end
  end
end
