# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::SharedSwimmerIds do
  let(:andrea) { 'M|DODARO|ANDREA|2002|asd Anzianotti Nuoto' }
  let(:matteo) { 'M|DODARO|MATTEO|2002|asd Anzianotti Nuoto' }

  def entry(key, swimmer_id) = { 'key' => key, 'swimmer_id' => swimmer_id }

  describe '.same_swimmer?' do
    it 'is false for twins of one team (different first names)' do
      expect(described_class.same_swimmer?(andrea, matteo)).to be(false)
    end

    it 'is false for homonyms on two teams' do
      expect(described_class.same_swimmer?('F|REVIGLIO|CHIARA|1983|Rapallo Nuoto ssd', 'F|REVIGLIO|CHIARA|1983|Nuotatori Genovesi ssd')).to be(false)
    end

    it 'is false for the same name with two years of birth' do
      expect(described_class.same_swimmer?('M|ROSSI|MARIO|1980|Team', 'M|ROSSI|MARIO|1981|Team')).to be(false)
    end

    it 'is true for a gender-less relay leg key of the same swimmer' do
      expect(described_class.same_swimmer?(andrea, '|DODARO|ANDREA|2002|asd Anzianotti Nuoto')).to be(true)
    end

    it 'is true for another capitalisation or spacing of the same name' do
      expect(described_class.same_swimmer?(andrea, 'M|Dodaro|Andrea|2002|asd  Anzianotti Nuoto')).to be(true)
    end

    it 'is true when the year or the team is missing on one side' do
      expect(described_class.same_swimmer?(andrea, '|DODARO|ANDREA||asd Anzianotti Nuoto')).to be(true)
      expect(described_class.same_swimmer?(andrea, 'M|DODARO|ANDREA|2002')).to be(true)
    end
  end

  describe '.groups' do
    it 'lists the ids held by two different swimmers, with their entries' do
      swimmers = [entry(andrea, 49_357), entry(matteo, 49_357), entry('M|BOSCO|FRANCESCO|1988|Team', 12)]

      expect(described_class.groups(swimmers)).to eq(49_357 => [entry(andrea, 49_357), entry(matteo, 49_357)])
    end

    it 'ignores an id held by several keys of the same swimmer, and new swimmers' do
      swimmers = [entry(andrea, 49_357), entry('|DODARO|ANDREA|2002|asd Anzianotti Nuoto', 49_357), entry(matteo, nil), entry(matteo, nil)]

      expect(described_class.groups(swimmers)).to be_empty
    end
  end
end
