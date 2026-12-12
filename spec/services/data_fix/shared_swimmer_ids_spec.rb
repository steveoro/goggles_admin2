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

    # Meeting 20186: the PDF cuts the team name at two widths (relay rows, individual rows).
    context 'with two spellings of a team' do
      let(:name) { "#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name}" }
      let(:short_key) { "F|#{name}|2006|All Round Sport & Wellne" }
      let(:long_key) { "F|#{name}|2006|All Round Sport & Wellnes" }

      it 'is false without team ids (the team names differ)' do
        expect(described_class.same_swimmer?(short_key, long_key)).to be(false)
      end

      it 'is true when both team keys are bound to the same team id' do
        team_ids = { 'All Round Sport & Wellne' => 1331, 'All Round Sport & Wellnes' => 1331 }
        expect(described_class.same_swimmer?(short_key, long_key, team_ids:)).to be(true)
      end

      it 'accepts a lambda as team ids' do
        expect(described_class.same_swimmer?(short_key, long_key, team_ids: ->(_team_key) { 1331 })).to be(true)
      end

      it 'is false when they are bound to two teams, or one is not bound' do
        expect(described_class.same_swimmer?(short_key, long_key, team_ids: { 'All Round Sport & Wellne' => 1331, 'All Round Sport & Wellnes' => 7 })).to be(false)
        expect(described_class.same_swimmer?(short_key, long_key, team_ids: { 'All Round Sport & Wellnes' => 1331 })).to be(false)
      end

      it 'keeps homonyms of the same year on two teams apart' do
        team_ids = { 'Rapallo Nuoto ssd' => 1, 'Nuotatori Genovesi ssd' => 2 }
        expect(described_class.same_swimmer?("F|#{name}|1983|Rapallo Nuoto ssd", "F|#{name}|1983|Nuotatori Genovesi ssd", team_ids:)).to be(false)
      end
    end
  end

  describe '.team_ids_for' do
    it 'maps the bound Phase 2 team keys to their team id (first entry of a key wins)' do
      teams = [{ 'key' => 'A', 'team_id' => 5 }, { 'key' => 'B', 'team_id' => nil }, { 'key' => 'A', 'team_id' => 6 }, { 'key' => 'C', 'team_id' => '7' }]
      expect(described_class.team_ids_for(teams)).to eq('A' => 5, 'C' => 7)
    end
  end

  describe '.annotate_same_swimmers!' do
    let(:team_ids) { { 'All Round Sport & Wellne' => 1331, 'All Round Sport & Wellnes' => 1331 } }

    it 'marks a new swimmer with the key of the same swimmer: a bound one first, else the first new one' do
      new_name = "#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name}"
      bound_name = "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name}"
      first_new = entry("F|#{new_name}|2006|All Round Sport & Wellne", nil)
      second_new = entry("F|#{new_name}|2006|All Round Sport & Wellnes", nil)
      new_twin = entry("F|#{bound_name}|1969|All Round Sport & Wellnes", nil)
      bound = entry("F|#{bound_name}|1969|All Round Sport & Wellne", 10_610)
      swimmers = [first_new, second_new, new_twin, bound, entry(andrea, nil)]

      expect(described_class.annotate_same_swimmers!(swimmers, team_ids:)).to eq(2)
      expect(swimmers.pluck('same_swimmer_as'))
        .to eq([nil, first_new['key'], bound['key'], nil, nil])
    end

    it 'clears a stale mark' do
      swimmers = [entry(andrea, nil).merge('same_swimmer_as' => 'old')]
      described_class.annotate_same_swimmers!(swimmers, team_ids:)
      expect(swimmers.first).not_to have_key('same_swimmer_as')
    end
  end

  describe '.groups' do
    it 'lists the ids held by two different swimmers, with their entries' do
      swimmers = [entry(andrea, 49_357), entry(matteo, 49_357), entry('M|BOSCO|FRANCESCO|1988|Team', 12)]

      expect(described_class.groups(swimmers)).to eq(49_357 => [entry(andrea, 49_357), entry(matteo, 49_357)])
    end

    it 'ignores an id held by two spellings of the same team (team ids)' do
      name = "#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name}"
      short_key = "F|#{name}|1996|All Round Sport & Wellne"
      long_key = "F|#{name}|1996|All Round Sport & Wellnes"
      swimmers = [entry(short_key, 23_632), entry(long_key, 23_632)]

      expect(described_class.groups(swimmers)).to eq(23_632 => swimmers)
      expect(described_class.groups(swimmers, team_ids: { 'All Round Sport & Wellne' => 1331, 'All Round Sport & Wellnes' => 1331 })).to be_empty
    end

    it 'ignores an id held by several keys of the same swimmer, and new swimmers' do
      swimmers = [entry(andrea, 49_357), entry('|DODARO|ANDREA|2002|asd Anzianotti Nuoto', 49_357), entry(matteo, nil), entry(matteo, nil)]

      expect(described_class.groups(swimmers)).to be_empty
    end
  end
end
