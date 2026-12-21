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

  # (0.20.44) The years of the cards, not of the keys: the operator may give a yearless relay key another year (the
  # Step 3 questions read the cards since 0.20.42).
  describe 'the years of the cards' do
    let(:last_name) { "#{FFaker::NameIT.last_name} #{FFaker::NameIT.last_name}".upcase }
    let(:first_name) { FFaker::NameIT.first_name.upcase }
    let(:whole_key) { "M|#{last_name}|#{first_name}|1980|Team Card" }
    let(:yearless_key) { "|#{last_name}|#{first_name}||Team Card" }

    it 'can only keep two keys apart' do
      expect(described_class.same_swimmer?(whole_key, yearless_key, years: [1980, 1975])).to be(false)
      expect(described_class.same_swimmer?(whole_key, yearless_key, years: [nil, 1975])).to be(false)
      expect(described_class.same_swimmer?(whole_key, yearless_key, years: [1980, nil])).to be(true)
      expect(described_class.same_swimmer?(whole_key, whole_key.sub('|1980|', '|1908|'), years: [1980, 1980])).to be(false)
    end

    it 'keep a yearless key whose card has another year apart from a new or a bound key', :aggregate_failures do
      [nil, 42].each do |whole_id|
        entries = [entry(whole_key, whole_id), entry(yearless_key, nil).merge('year_of_birth' => 1975)]
        expect(described_class.annotate_same_swimmers!(entries)).to eq(0)
        expect(entries.last).not_to have_key('same_swimmer_as')
      end
    end

    it 'still mark a yearless key whose card has no year or the same year', :aggregate_failures do
      [nil, '1980'].each do |year|
        entries = [entry(whole_key, nil), entry(yearless_key, nil).merge('year_of_birth' => year)]
        expect(described_class.annotate_same_swimmers!(entries)).to eq(1)
        expect(entries.last['same_swimmer_as']).to eq(whole_key)
      end
    end

    # (0.20.44 review) two keys printed with the same year are one swimmer: a year corrected on one card follows
    it 'still mark two keys printed with the same year when one card corrects it, new or bound', :aggregate_failures do
      gendered = whole_key
      genderless = whole_key.sub(/\AM\|/, '|')
      entries = [entry(gendered, nil).merge('year_of_birth' => 1981), entry(genderless, nil)]
      expect(described_class.annotate_same_swimmers!(entries)).to eq(1)
      expect(entries.last['same_swimmer_as']).to eq(gendered)

      bound = [entry(gendered, 77).merge('year_of_birth' => 1981), entry(genderless, nil)]
      expect(described_class.annotate_same_swimmers!(bound)).to eq(1)
      expect(bound.last['same_swimmer_as']).to eq(gendered)
    end

    it 'ask about two keys printed with two years whose cards say the same one, never mark them (0.20.42)' do
      other_key = whole_key.sub('|1980|', '|1908|')
      entries = [entry(whole_key, nil), entry(other_key, nil).merge('year_of_birth' => 1980)]
      expect(described_class.annotate_same_swimmers!(entries)).to eq(0)
      expect(described_class.new_swimmer_twins(entries)).to eq(["#{whole_key} + #{other_key}"])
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

    # (0.20.42) Step 3 of a 2,000-swimmer meeting: only the keys with the same last name are compared
    it 'compares a new swimmer only with the keys of the same last name' do
      swimmers = Array.new(60) do |index|
        last = "#{FFaker::NameIT.last_name.upcase.delete("' ")}#{(65 + (index / 26)).chr}#{(65 + (index % 26)).chr}"
        entry("M|#{last}|#{FFaker::NameIT.first_name.upcase}|1990|asd Anzianotti Nuoto", index.even? ? nil : 1000 + index)
      end
      allow(described_class).to receive(:same_swimmer?).and_call_original

      expect(described_class.annotate_same_swimmers!(swimmers)).to eq(0)
      expect(described_class).to have_received(:same_swimmer?).at_most(60).times
    end

    it 'pairs a new swimmer only with the new swimmers of its year' do
      swimmers = Array.new(60) do |index|
        entry("M|#{FFaker::NameIT.last_name.upcase.delete("' ")}|#{FFaker::NameIT.first_name.upcase}|#{1930 + index}|asd Anzianotti Nuoto", nil)
      end
      allow(described_class).to receive(:twins?).and_call_original

      expect(described_class.new_swimmer_twins(swimmers)).to be_empty
      expect(described_class).to have_received(:twins?).at_most(60).times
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

  # 0.20.35: one NEW swimmer printed whole in one event and cut by the column width in another (Christmas Swim 2026,
  # season 262: '...|FRANCESCO GIUSEPPE|2004|...' and '...|FRANCESCO GIUS|2004|...').
  describe 'a name cut by the column width' do
    let(:team) { 'ICOS SPORTING CLUB' }
    let(:last_name) { FFaker::NameIT.last_name.upcase.delete("'") }
    let(:first_name) do
      names = []
      names << FFaker::NameIT.first_name.upcase.delete("'") while names.join(' ').length < 20
      names.join(' ')
    end
    let(:cut_first) { first_name[0, first_name.length - 3].strip }
    let(:full_key) { "M|#{last_name}|#{first_name}|2004|#{team}" }
    let(:cut_key) { "M|#{last_name}|#{cut_first}|2004|#{team}" }

    it 'is the same swimmer, in both orders' do
      expect(described_class.same_swimmer?(full_key, cut_key)).to be(true)
      expect(described_class.same_swimmer?(cut_key, full_key)).to be(true)
    end

    it 'is not the same swimmer with another year, a missing year or another team' do
      expect(described_class.same_swimmer?(full_key, cut_key.sub('|2004|', '|2005|'))).to be(false)
      expect(described_class.same_swimmer?(full_key, cut_key.sub('|2004|', '||'))).to be(false)
      expect(described_class.same_swimmer?(full_key, cut_key.sub(team, 'Another Team ssd'))).to be(false)
    end

    it 'is not the same swimmer when the shorter name is under the cut length (a short prefix)' do
      short_last = last_name[0, 4]
      short_first = first_name.split.first[0, 4]
      expect(described_class.same_swimmer?("M|#{short_last}|#{short_first}|2004|#{team}", "M|#{short_last}|#{short_first}XYZ|2004|#{team}"))
        .to be(false)
    end

    it 'marks the cut entry as the same swimmer as the whole one, wherever it is in the list' do
      entries = [entry(cut_key, nil), entry(full_key, nil)]
      expect(described_class.annotate_same_swimmers!(entries)).to eq(1)
      expect(entries.first['same_swimmer_as']).to eq(full_key)
      expect(entries.last).not_to have_key('same_swimmer_as')
    end

    it 'does not count two keys of one bound swimmer (whole and cut) as a shared id' do
      expect(described_class.groups([entry(full_key, 42), entry(cut_key, 42)])).to be_empty
    end

    # (0.20.35 review fixes)
    it 'is not the same swimmer with another gender or without a team on one side' do
      expect(described_class.same_swimmer?(full_key, cut_key.sub(/\AM\|/, 'F|'))).to be(false)
      expect(described_class.same_swimmer?(full_key, cut_key.delete_suffix("|#{team}"))).to be(false)
      expect(described_class.same_swimmer?(full_key, cut_key, cut: false)).to be(false)
    end

    # (0.20.44 review) a card year counts only for a key printed without one: both keys print 2004
    it 'still asks about a new whole name whose card has another year than the bound cut one (both print a year)' do
      entries = [entry(cut_key, 42), entry(full_key, nil).merge('year_of_birth' => 2005)]
      expect(described_class.new_swimmer_twins(entries)).to eq(["#{full_key} + #{cut_key}"])
    end

    it 'never folds a new key onto a bound key by the cut alone: the pair waits for the operator' do
      entries = [entry(cut_key, 42), entry(full_key, nil)]
      expect(described_class.annotate_same_swimmers!(entries)).to eq(0)
      expect(described_class.new_swimmer_twins(entries)).to eq(["#{full_key} + #{cut_key}"])

      entries.last['alias_of'] = cut_key
      described_class.annotate_same_swimmers!(entries)
      expect(entries.last['same_swimmer_as']).to eq(cut_key)
      expect(described_class.new_swimmer_twins(entries)).to be_empty
    end

    it "keeps two new keys apart on the operator's 'two swimmers' answer, given on either card" do
      [[entry(cut_key, nil).merge('not_twin_of' => [full_key]), entry(full_key, nil)],
       [entry(cut_key, nil), entry(full_key, nil).merge('not_twin_of' => [cut_key])]].each do |entries|
        expect(described_class.annotate_same_swimmers!(entries)).to eq(0)
        expect(described_class.new_swimmer_twins(entries)).to be_empty
      end
    end

    # (0.20.42) the year of the card, the key's when the card has none
    it 'pairs two new keys on the years of their cards' do
      short_last = last_name[0, 4]
      short_first = first_name.split.first[0, 4]
      key = "M|#{short_last}|#{short_first}|2004|#{team}"
      longer = "M|#{short_last}|#{short_first}XY|2004|#{team}"
      without_year = entry(longer.sub('|2004|', '||'), nil).merge('year_of_birth' => 2004)
      expect(described_class.new_swimmer_twins([entry(key, nil), without_year])).to eq(["#{key} + #{without_year['key']}"])

      other_year = entry(longer, nil).merge('year_of_birth' => 2005)
      expect(described_class.new_swimmer_twins([entry(key, nil).merge('year_of_birth' => 2004), other_year])).to be_empty
    end

    it 'flags a fold made by the cut alone, so that the card offers the other answer' do
      entries = [entry(cut_key, nil), entry(full_key, nil)]
      described_class.annotate_same_swimmers!(entries)
      expect(entries.first['same_swimmer_cut']).to be(true)

      same_names = [entry(full_key, nil), entry(full_key.sub('|2004|', '||'), nil)]
      described_class.annotate_same_swimmers!(same_names)
      expect(same_names.last['same_swimmer_as']).to eq(full_key)
      expect(same_names.last).not_to have_key('same_swimmer_cut')
    end
  end
end
