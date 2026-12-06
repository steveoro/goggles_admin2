# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::DbComparison::Names do
  describe '.match_one' do
    it 'matches the same name whatever the case, accents and punctuation' do
      expect(described_class.match_one("D'Angelò  Mario", 'DANGELO MARIO')).to eq(:exact)
      expect(described_class.match_one("D'Angelò Mario", 'D ANGELO MARIO')).to eq(:exact)
    end

    it 'matches a name cut in the middle of a word when it is long enough' do
      expect(described_class.match_one('MONDINELLI ALESSAND', 'MONDINELLI ALESSANDRO')).to eq(:prefix)
    end

    it 'matches a name that misses its last word' do
      expect(described_class.match_one('ROSSI MARIO', 'ROSSI MARIO GIUSEPPE')).to eq(:prefix)
    end

    it 'does not match a short name cut inside a word' do
      expect(described_class.match_one('ROSSI MARIA', 'ROSSI MARIANGELA')).to be_nil
    end

    it 'does not match two different names of the same length (15 characters or more)' do
      expect(described_class.match_one('ZANINI FRANCESCA', 'RITARDO VERONICA')).to be_nil
    end
  end

  describe '.team_match?' do
    it 'matches a cut team name' do
      expect(described_class.team_match?('G.A.M. TEAM SSD - BRES', ['G.A.M. TEAM SSD - BRESCIA'])).to be(true)
    end

    it 'does not match two different team names of the same length' do
      expect(described_class.team_match?('AQUATIC CENTER SSD', ['STRADIVARI NUOTO X'])).to be(false)
    end
  end
end
