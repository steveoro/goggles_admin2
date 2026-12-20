# frozen_string_literal: true

require 'rails_helper'

# 0.20.35 / 0.20.36: the operator's answer on a Step 2 or Step 3 card about a twin card, kept consistent on both.
RSpec.describe DataFix::TwinAnswers do
  def entries = [{ 'key' => 'A' }, { 'key' => 'B' }, { 'key' => 'C' }]

  def by_key(list) = list.index_by { |entry| entry['key'] }

  it "stores 'same', 'apart' and 'clear' on both cards, the latest answer about a pair winning" do
    list = entries
    cards = by_key(list)
    described_class.store!(cards['A'], list, 'apart:B')
    expect(cards['A']['not_twin_of']).to eq(['B'])
    expect(cards['B']['not_twin_of']).to eq(['A'])

    described_class.store!(cards['B'], list, 'same:A')
    expect(cards['B']['alias_of']).to eq('A')
    expect(cards['A']).not_to have_key('not_twin_of')
    expect(cards['B']).not_to have_key('not_twin_of')

    described_class.store!(cards['A'], list, 'apart:B')
    expect(cards['B']).not_to have_key('alias_of')

    described_class.store!(cards['A'], list, 'clear:')
    expect(cards['A'].keys).to eq(['key'])
    expect(cards['B'].keys).to eq(['key'])
  end

  it 'stores the end of a chain, flattens the cards pointing at the answering one, never stores a loop' do
    list = entries
    cards = by_key(list)
    described_class.store!(cards['A'], list, 'same:B')
    described_class.store!(cards['B'], list, 'same:C')
    expect(cards['A']['alias_of']).to eq('C')
    expect(cards['B']['alias_of']).to eq('C')

    described_class.store!(cards['C'], list, 'same:A')
    expect(cards['C']).not_to have_key('alias_of')
  end

  it 'ignores an answer naming a card that is not in the list, or the card itself' do
    list = entries
    cards = by_key(list)
    described_class.store!(cards['A'], list, 'same:Z')
    described_class.store!(cards['A'], list, 'same:A')
    expect(cards['A'].keys).to eq(['key'])
  end
end
