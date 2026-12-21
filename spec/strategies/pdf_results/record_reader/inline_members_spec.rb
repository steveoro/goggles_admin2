# frozen_string_literal: true

require 'rails_helper'

# (0.20.47 final review) The leg time each DBMEETING relay member prints in brackets: "(00 29 24)" = 29.24, kept as
# printed (Tokens.lap_hundredths reads it), so that the validation finds its words on the page.
RSpec.describe PdfResults::RecordReader::InlineMembers, type: :strategy do
  subject(:members) { described_class.new('-') }

  let(:word) { Struct.new(:text, :left) }
  let(:first_name) { FFaker::NameIT.first_name.upcase }
  let(:last_name) { FFaker::NameIT.last_name.upcase }

  # Reads one printed line of member text.
  def read_line(text)
    words = text.split.each_with_index.map { |token, index| word.new(token, index * 10.0) }
    members.read(Struct.new(:line).new(Struct.new(:words).new(words)))
  end

  it 'gives each member the leg time of its brackets, as printed', :aggregate_failures do
    read_line("#{last_name} #{first_name} (00 29 24) - #{first_name} #{last_name} (01 02 50)")
    expect(members.names).to eq(["#{last_name} #{first_name}", "#{first_name} #{last_name}"])
    expect(members.legs).to eq(['00 29 24', '01 02 50'])
  end

  it 'joins a leg time wrapped onto the next line' do
    read_line("#{last_name} #{first_name} (00 30 10) - #{first_name} #{last_name} (00")
    read_line('27 34)')
    expect(members.legs).to eq(['00 30 10', '00 27 34'])
  end

  it 'gives no leg time to a member whose brackets hold a word or nothing' do
    read_line("#{last_name} (SQUAL.) - #{first_name} () - #{first_name} #{last_name}")
    expect(members.legs).to eq([nil, nil, nil])
  end

  it 'keeps digits making no time as printed, for the lap solver to flag them' do
    read_line("#{last_name} #{first_name} (00 36 100)")
    expect(members.legs).to eq(['00 36 100'])
  end
end
