# frozen_string_literal: true

require 'rails_helper'

# A no-show printed with no points: its name and team stack over two lines or more and nothing on the row says where
# the team starts. The Assembler flags the row :name_or_team with the text of the first line; the document settles it
# against the teams of its other rows (RecordReader::NameOrTeam).
RSpec.describe PdfResults::RecordReader::NameOrTeam, type: :strategy do
  let(:surname) { FFaker::NameIT.last_name.upcase }
  let(:given_name) { FFaker::NameIT.first_name.upcase }
  let(:line) { FFaker::NameIT.first_name.upcase }

  def flag(text) = PdfResults::Records::Flag.new(code: :name_or_team, message: text, page: 1, severity: :warn)

  def result(name:, team:, flags: []) = PdfResults::Records::Result.new(name:, team:, flags:)

  def settle(*results)
    described_class.settle([PdfResults::Records::Event.new(title: '50 SL', results:)])
    results
  end

  it 'moves the line to the name when the rest is a team of the document and the whole text is not', :aggregate_failures do
    row = result(name: "#{surname} #{given_name}", team: "#{line} NUOTO CLUB 2000", flags: [flag(line)])
    settle(row, result(name: 'OTHER ONE', team: 'NUOTO CLUB 2000'))

    expect(row.to_h.slice(:name, :team)).to eq(name: "#{surname} #{given_name} #{line}", team: 'NUOTO CLUB 2000')
    expect(row.flags).to be_empty
  end

  it 'keeps a team wrapped over two lines when the whole text is a team of the document', :aggregate_failures do
    row = result(name: "#{surname} #{given_name}", team: 'POLISPORTIVA RICCIONE ASD', flags: [flag('POLISPORTIVA')])
    settle(row, result(name: 'OTHER ONE', team: 'POLISPORTIVA RICCIONE ASD'))

    expect(row.to_h.slice(:name, :team)).to eq(name: "#{surname} #{given_name}", team: 'POLISPORTIVA RICCIONE ASD')
    expect(row.flags).to be_empty
  end

  it 'leaves the row flagged when no team of the document settles it', :aggregate_failures do
    row = result(name: "#{surname} #{given_name}", team: "#{line} NUOTO CLUB 2000", flags: [flag(line)])
    settle(row, result(name: 'OTHER ONE', team: 'SWIM TEAM'))

    expect(row.to_h.slice(:name, :team)).to eq(name: "#{surname} #{given_name}", team: "#{line} NUOTO CLUB 2000")
    expect(row.flags.map(&:code)).to eq([:name_or_team])
  end

  it 'leaves the row flagged when both readings are teams of the document' do
    row = result(name: "#{surname} #{given_name}", team: 'AQUA NUOTO CLUB', flags: [flag('AQUA')])
    settle(row, result(name: 'OTHER ONE', team: 'AQUA NUOTO CLUB'), result(name: 'OTHER TWO', team: 'NUOTO CLUB'))

    expect(row.flags.map(&:code)).to eq([:name_or_team])
  end
end
