# frozen_string_literal: true

require 'rails_helper'

# PdfResults::RecordReader::EventBook: a swim printed in two listings is merged once, its whole names kept; a swim
# printed again in the same listing is kept once (F6 + F3 review minors of 0.20.23).
RSpec.describe PdfResults::RecordReader::EventBook, type: :strategy do
  subject(:book) { described_class.new }

  let(:relay_info) { { length: 50, stroke: 'MI', gender: 'X', relay: true } }
  let(:swim_info) { { length: 50, stroke: 'SL', gender: 'F', relay: false } }
  let(:last_name) { FFaker::NameIT.last_name.upcase }
  let(:first_name) { FFaker::NameIT.first_name }
  let(:legs) do
    Array.new(4) { |index| PdfResults::Records::RelaySwimmer.new(name: index.zero? ? "#{last_name} #{first_name}" : "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name}", year: 1970 + index) }
  end

  def result(**fields)
    PdfResults::Records::Result.new(page: 1, laps: [], swimmers: [], words: [], flags: [], **fields)
  end

  # Adds +results+ as one listing each of the event of +info+. => the event
  def listings(info, *results)
    event = nil
    results.each do |one|
      event = book.open('title', info)
      book.add(event, one, summary: false)
    end
    event
  end

  describe 'the whole name of a swim printed in two listings' do
    it 'still takes the whole team name a copy cuts short' do
      event = listings(relay_info, result(relay_name: 'Amici Nuoto', team: 'Amici Nuoto', timing: "2'10.00", lane: '3', swimmers: legs),
                       result(relay_name: 'Amici Nuoto VVF Modena', team: 'Amici Nuoto VVF Modena', timing: "2'10.00", lane: '3', swimmers: legs))
      expect(event.results.map(&:relay_name)).to eq(['Amici Nuoto VVF Modena'])
    end

    it "keeps the first copy's casing of two names equal apart from case", :aggregate_failures do
      upper = "#{last_name} #{first_name.upcase}"
      mixed = "#{last_name} #{first_name}"
      [[upper, mixed], [mixed, upper]].each do |(first, second)|
        book = described_class.new
        event = nil
        [first, second].each do |name|
          event = book.open('title', swim_info)
          book.add(event, result(name:, year: 1980, timing: '30.10', lane: '4'), summary: false)
        end
        expect(event.results.map(&:name)).to eq([first])
      end
    end
  end

  describe 'a swim printed again in the same listing' do
    let(:event) { book.open('title', swim_info) }

    it 'keeps two different swimmers of one listing, same year and time, one name the start of the other' do
      short = "#{last_name} #{first_name.upcase}"
      [result(name: short, year: 1980, timing: '30.10'), result(name: "#{short}NA", year: 1980, timing: '30.10')]
        .each { |one| book.add(event, one, summary: false) }
      expect(event.results.map(&:name)).to eq([short, "#{short}NA"])
    end

    it 'keeps once the same swimmer printed again under another heading (FICR over-80 "Misti")', :aggregate_failures do
      name = "#{last_name} #{first_name.upcase}"
      [result(name:, year: 1940, timing: '50.10', category: 'M85', gender: 'F'),
       result(name:, year: 1940, timing: '50.10', category: 'M80')].each { |one| book.add(event, one, summary: false) }
      expect(event.results.size).to eq(1)
      expect(book.flags.map(&:code)).to eq([:repeated])
    end

    # (0.20.45 final review; Le Bandie 2026: a no-show relay printed twice, "FC" on the second copy only) the out-of-race
    # marker is data, not a note on one reading: the copy kept takes it, its other flags stay its own
    it 'gives the copy kept the out-of-race flag of the copy left out', :aggregate_failures do
      fc = PdfResults::Records::Flag.new(code: :out_of_race, message: 'out of race: FC', page: 1, severity: :warn)
      spill = PdfResults::Records::Flag.new(code: :spill, message: 'moved: X', page: 1, severity: :warn)
      name = "#{last_name} #{first_name.upcase}"
      [result(name:, year: 1980, timing: '30.10', gender: 'F'), result(name:, year: 1980, timing: '30.10', flags: [fc, spill])]
        .each { |one| book.add(event, one, summary: false) }
      expect(event.results.size).to eq(1)
      expect(event.results.first.flags).to eq([fc])
    end
  end

  # Friuli 2025: two copies of a swim both print "FC": one :out_of_race flag, not two.
  it 'keeps one flag per code and message on a swim merged from two copies', :aggregate_failures do
    flag = -> { PdfResults::Records::Flag.new(code: :out_of_race, message: 'out of race: FC', page: 1, severity: :warn) }
    other = PdfResults::Records::Flag.new(code: :spill, message: 'moved: X', page: 2, severity: :warn)
    name = "#{last_name} #{first_name.upcase}"
    event = listings(swim_info, result(name:, year: 1980, timing: '30.10', flags: [flag.call]),
                     result(name:, year: 1980, timing: '30.10', flags: [flag.call, other]))
    expect(event.results.size).to eq(1)
    expect(event.results.first.flags.map { |one| [one.code, one.message] }).to eq([[:out_of_race, 'out of race: FC'], [:spill, 'moved: X']])
  end
end
