# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::RelayGender do
  def resolve(printed: nil, members: [], event: nil, legs: nil)
    described_class.resolve(printed:, member_genders: members, event_gender: event, legs:)
  end

  it 'takes the printed gender first' do
    expect(resolve(printed: 'F', members: %w[M M M M], event: 'M')).to have_attributes(code: 'F', source: 'printed')
  end

  it 'reads a complete relay of one gender, and two genders among the members as mixed' do
    expect(resolve(members: %w[M M M M])).to have_attributes(code: 'M', source: 'members')
    expect(resolve(members: %w[F F F F])).to have_attributes(code: 'F', source: 'members')
    expect(resolve(members: ['M', nil, 'F', nil], event: 'M')).to have_attributes(code: 'X', source: 'members')
  end

  it 'never takes one gender from a partly known relay: the event decides, else unresolved' do
    expect(resolve(members: ['M', 'M', nil, 'M'], event: 'X')).to have_attributes(code: 'X', source: 'event')
    expect(resolve(members: %w[M M M])).to have_attributes(code: nil, source: 'unresolved')
    expect(resolve(members: %w[M M M M M M], legs: 6)).to have_attributes(code: 'M', source: 'members')
  end

  it 'reads the gender words' do
    expect(%w[Maschi Femmine Misti X mixed].map { |text| described_class.normalize(text) }).to eq(%w[M F X X X])
    expect(described_class.normalize('')).to be_nil
  end
end
