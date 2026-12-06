# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Records do
  it 'builds keyword structs with nil defaults' do
    result = described_class::Result.new(name: 'ROSSI MARIO', timing: "1'02.30")
    expect(result.name).to eq('ROSSI MARIO')
    expect(result.rank).to be_nil
  end

  it 'rejects positional construction' do
    expect { described_class::Lap.new(50, '30.00') }.to raise_error(ArgumentError)
  end

  it 'defines every struct of the contract' do
    names = %i[Flag Lap RelaySwimmer Result Event Meeting PageStat TeamRank Document]
    expect(names.all? { |n| described_class.const_defined?(n) }).to be true
  end
end
