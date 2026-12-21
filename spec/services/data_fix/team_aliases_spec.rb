# frozen_string_literal: true

require 'rails_helper'

# F5 (0.20.36): one team printed two ways in one source (cut by the column width, or two spellings bound to one team)
# is one team key downstream.
RSpec.describe DataFix::TeamAliases do
  let(:whole) { 'All Round Sport & Wellnes' }
  let(:cut) { 'All Round Sport & Wellne' }

  def team(key, team_id = nil, **extra) = { 'key' => key, 'team_id' => team_id }.merge(extra.transform_keys(&:to_s))

  describe '.aliases' do
    it 'merges two keys bound to the same team, the longest name kept' do
      expect(described_class.aliases([team('ASD RN Flegrea', 7), team('ASD RARI NANTES Flegrea', 7)]))
        .to eq('ASD RN Flegrea' => 'ASD RARI NANTES Flegrea')
    end

    it 'merges two new keys, one cut in the middle of a word, the whole name kept' do
      expect(described_class.aliases([team(cut), team(whole)])).to eq(cut => whole)
      expect(described_class.aliases([team(whole), team(cut)])).to eq(cut => whole)
    end

    it 'never merges on its own: two team ids, a cut between two words, a short name, a new key with a bound one' do
      expect(described_class.aliases([team('ASD RN Flegrea', 7), team('ASD RARI NANTES Flegrea', 8)])).to be_empty
      expect(described_class.aliases([team('Rari Nantes Roma'), team('Rari Nantes Roma Nord')])).to be_empty
      expect(described_class.aliases([team('Nuoto Club'), team('Nuoto Clubbing')])).to be_empty
      expect(described_class.aliases([team(cut, 7), team(whole)])).to be_empty
    end

    it 'never merges two keys the operator called two teams, on either card' do
      expect(described_class.aliases([team(cut, nil, not_twin_of: [whole]), team(whole)])).to be_empty
      expect(described_class.aliases([team('ASD RN Flegrea', 7), team('ASD RARI NANTES Flegrea', 7, not_twin_of: ['ASD RN Flegrea'])])).to be_empty
    end

    it "follows the operator's answer, a bound key kept before a longer new one" do
      expect(described_class.aliases([team(cut, 7), team(whole, nil, alias_of: cut)])).to eq(whole => cut)
      expect(described_class.aliases([team('Rari Nantes Roma'), team('Rari Nantes Roma Nord', nil, alias_of: 'Rari Nantes Roma')]))
        .to eq('Rari Nantes Roma' => 'Rari Nantes Roma Nord')
    end

    it 'never joins two team ids: the answer that would is left out and asked again' do
      teams = [team('Alpha Swim Team', 7), team('Alpha Swim Team Master', nil, alias_of: 'Alpha Swim Team'),
               team('Beta Swim Club', 8, alias_of: 'Alpha Swim Team Master')]
      expect(described_class.aliases(teams)).to eq('Alpha Swim Team Master' => 'Alpha Swim Team')
      expect(described_class.twin_pairs(teams).map { |pair| pair.pluck('key').sort }).to eq([['Alpha Swim Team Master', 'Beta Swim Club']])
    end

    # (review of 0.20.36) one "two teams" answer keeps the rest of the group together
    it 'keeps the other keys of a group together around one "two teams" answer' do
      shorter = 'All Round Sport & Well'
      teams = [team(whole), team(cut), team(shorter, nil, not_twin_of: [whole])]
      expect(described_class.aliases(teams)).to eq(cut => whole)
      expect(described_class.twin_pairs(teams)).to be_empty
    end

    # (0.20.42) case, punctuation and spaces only: one team, at any length
    it 'merges two new keys equal once normalised, the first one kept on equal names' do
      expect(described_class.aliases([team('Roma-Nuoto Master'), team('ROMA NUOTO MASTER')])).to eq('ROMA NUOTO MASTER' => 'Roma-Nuoto Master')
      expect(described_class.aliases([team('CN UISP'), team('C.N. Uisp')])).to eq('CN UISP' => 'C.N. Uisp')
    end

    it 'asks about a new key equal to a bound one once normalised' do
      teams = [team('Roma-Nuoto Master', 7), team('ROMA NUOTO MASTER')]
      expect(described_class.aliases(teams)).to be_empty
      expect(described_class.twin_pairs(teams).map { |pair| pair.pluck('key') }).to eq([['Roma-Nuoto Master', 'ROMA NUOTO MASTER']])
    end

    # (0.20.42) the joins follow the list order, whatever the buckets of the pair loops
    it 'joins in the order of the list: the first join decides which one a "two teams" answer refuses' do
      shorter = 'All Round Sport & Well'
      expect(described_class.aliases([team(shorter, nil, not_twin_of: [whole]), team(cut), team(whole)])).to eq(shorter => cut)
      expect(described_class.aliases([team(whole), team(cut), team(shorter, nil, not_twin_of: [whole])])).to eq(cut => whole)
    end

    # (0.20.42) Step 2 of a meeting with hundreds of new team keys: only the keys that can be a cut are compared
    it 'compares only the keys that can be one cut short of the other' do
      teams = Array.new(60) { |index| team("#{(65 + (index / 26)).chr}#{(65 + (index % 26)).chr} #{FFaker::NameIT.last_name} Nuoto Club") }
      allow(described_class).to receive(:cut_of).and_call_original

      expect(described_class.aliases(teams)).to be_empty
      expect(described_class.twin_pairs(teams)).to be_empty
      expect(described_class).to have_received(:cut_of).at_most(60).times
    end

    it "follows the operator's answers over an automatic pair that contradicts them (no question left)" do
      shorter = 'All Round Sport & Well'
      teams = [team(whole, 7), team(cut, nil, not_twin_of: [whole]), team(shorter, nil, alias_of: whole)]
      teams.first['not_twin_of'] = [cut]
      expect(described_class.aliases(teams)).to eq(shorter => whole)
      expect(described_class.twin_pairs(teams)).to be_empty
    end

    # (review of 0.20.36) a cut in the middle of a word is joined on its own only from 20 characters (normalised)
    it 'asks about two new keys cut in the middle of a word under 20 characters' do
      teams = [team('Sport Club Roma'), team('Sport Club Romagna')]
      expect(described_class.aliases(teams)).to be_empty
      expect(described_class.twin_pairs(teams).size).to eq(1)
    end
  end

  describe '.twin_pairs and .annotate!' do
    it 'asks about a new key and a bound one cut short, either way, and about a cut between two words' do
      expect(described_class.twin_pairs([team(cut, 7), team(whole)]).map { |pair| pair.pluck('key') }).to eq([[cut, whole]])
      expect(described_class.twin_pairs([team(whole, 7), team(cut)]).size).to eq(1)
      expect(described_class.twin_pairs([team('Rari Nantes Roma'), team('Rari Nantes Roma Nord')]).size).to eq(1)
    end

    it 'asks nothing about an automatic pair, two team ids or an answered pair' do
      expect(described_class.twin_pairs([team(cut), team(whole)])).to be_empty
      expect(described_class.twin_pairs([team(cut, 7), team(whole, 8)])).to be_empty
      expect(described_class.twin_pairs([team(cut, 7), team(whole, nil, alias_of: cut)])).to be_empty
      expect(described_class.twin_pairs([team(cut, 7), team(whole, nil, not_twin_of: [cut])])).to be_empty
    end

    it 'marks the cards in memory: same team as (automatic or not), and the keys of an open question' do
      teams = [team(cut), team(whole), team('Gamma Nuoto Master Club', 7), team('Gamma Nuoto Master Clu'), team('Rari Nantes Roma', 9),
               team('Rari Nantes Roma Nord', nil, alias_of: 'Rari Nantes Roma')]
      expect(described_class.annotate!(teams)).to eq(1)

      by_key = teams.index_by { |entry| entry['key'] }
      expect(by_key[cut]).to include('same_team_as' => whole, 'same_team_auto' => true)
      expect(by_key['Rari Nantes Roma Nord']).to include('same_team_as' => 'Rari Nantes Roma')
      expect(by_key['Rari Nantes Roma Nord']).not_to have_key('same_team_auto')
      expect(by_key['Gamma Nuoto Master Clu']['twin_keys']).to eq(['Gamma Nuoto Master Club'])
      expect(by_key['Gamma Nuoto Master Club']['twin_keys']).to eq(['Gamma Nuoto Master Clu'])
      expect(by_key[whole].keys).not_to include('same_team_as', 'twin_keys')
    end
  end

  describe '.rewrite' do
    let(:last_name) { FFaker::NameIT.last_name.upcase.delete("'") }
    let(:first_name) { FFaker::NameIT.first_name }
    let(:cut_swimmer) { "F|#{last_name}|#{first_name}|2006|#{cut}" }
    let(:whole_swimmer) { "F|#{last_name}|#{first_name}|2006|#{whole}" }

    it 'gives an LT4 source the canonical team everywhere: teams, swimmer keys (merged), results and relay laps' do
      source = {
        'teams' => { cut => { 'name' => cut }, whole => { 'name' => whole } },
        'swimmers' => { cut_swimmer => { 'team' => cut, 'category' => nil }, whole_swimmer => { 'team' => whole, 'category' => 'M20' } },
        'events' => [{ 'relay' => false, 'results' => [{ 'swimmer' => cut_swimmer, 'team' => cut }] },
                     { 'relay' => true, 'results' => [{ 'team' => cut, 'laps' => [{ 'swimmer' => cut_swimmer }] }] }]
      }
      rewritten = described_class.rewrite(source, cut => whole)

      expect(rewritten['teams'].keys).to eq([whole])
      expect(rewritten['swimmers']).to eq(whole_swimmer => { 'team' => whole, 'category' => 'M20' })
      expect(rewritten['events'].first['results'].first).to eq('swimmer' => whole_swimmer, 'team' => whole)
      expect(rewritten['events'].last['results'].first).to eq('team' => whole, 'laps' => [{ 'swimmer' => whole_swimmer }])
      expect(source['teams'].keys).to eq([cut, whole])
    end

    it 'rewrites the team of the LT2 rows, only an exact team name, and leaves a source without aliases as it is' do
      source = { 'sections' => [{ 'rows' => [{ 'team' => cut, 'relay_name' => "#{cut} A" }] }] }
      expect(described_class.rewrite(source, cut => whole)).to eq('sections' => [{ 'rows' => [{ 'team' => whole, 'relay_name' => "#{cut} A" }] }])
      expect(described_class.rewrite(source, {})).to equal(source)
    end
  end
end
