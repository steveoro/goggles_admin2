# frozen_string_literal: true

require 'rails_helper'

# PdfResults::RecordReader::SwimKey: whether two results are the same swim printed in two listings.
RSpec.describe PdfResults::RecordReader::SwimKey, type: :strategy do
  let(:name) { "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name.upcase}ANNA" }
  let(:cut) { name[0..-3] }

  def result(**fields)
    PdfResults::Records::Result.new(page: 1, laps: [], swimmers: [], words: [], flags: [], **fields)
  end

  def same?(one, other, exact: false) = described_class.same_swim?(other, one, described_class.key_of(one), exact:)

  describe '.key_of' do
    it 'is [name, year, outcome] for a swimmer, [relay name, outcome] for a relay, nil without an outcome', :aggregate_failures do
      expect(described_class.key_of(result(name:, year: 1980, timing: '30.10'))).to eq([name, 1980, '30.10'])
      expect(described_class.key_of(result(relay_name: 'Team A', timing: "2'00.00"))).to eq(['Team A', "2'00.00"])
      expect(described_class.key_of(result(name:, year: 1980, status: 'DSQ'))).to eq([name, 1980, 'DSQ'])
      expect(described_class.key_of(result(name:, year: 1980))).to be_nil
    end
  end

  describe '.same_swim?' do
    it 'takes a name cut short for the same swimmer when the swim has a time, unless exact', :aggregate_failures do
      expect(same?(result(name:, year: 1980, timing: '30.10'), result(name: cut, year: 1980, timing: '30.10'))).to be(true)
      expect(same?(result(name:, year: 1980, timing: '30.10'), result(name: cut, year: 1980, timing: '30.10'), exact: true)).to be(false)
      expect(same?(result(name:, year: 1980, timing: '30.10'), result(name: name.downcase, year: 1980, timing: '30.10'), exact: true)).to be(true)
    end

    it 'needs the whole name when only a status tells the swim (no lane)' do
      expect(same?(result(name:, year: 1980, status: 'DSQ'), result(name: cut, year: 1980, status: 'DSQ'))).to be(false)
    end

    it 'tells two swims apart by their lanes, and by the laps both print', :aggregate_failures do
      expect(same?(result(name:, year: 1980, timing: '30.10', lane: '4'), result(name:, year: 1980, timing: '30.10', lane: '5'))).to be(false)
      lap = ->(timing) { PdfResults::Records::Lap.new(length: 25, timing:) }
      expect(same?(result(name:, year: 1980, timing: '30.10', laps: [lap.call('14.00')]),
                   result(name:, year: 1980, timing: '30.10', laps: [lap.call('14.50')]))).to be(false)
    end

    it 'tells two relays of a club without a time apart by their categories' do
      expect(same?(result(relay_name: 'Team A', status: 'NC', category: '120-159', lane: '6'),
                   result(relay_name: 'Team A', status: 'NC', category: '160-199', lane: '6'))).to be(false)
    end

    it 'takes the copy with the same status in the same lane, one with a time, the other without' do
      expect(same?(result(name:, year: 1980, status: 'DSQ', timing: '31.00', lane: '3'), result(name: cut, year: 1980, status: 'DSQ', lane: '3'))).to be(true)
    end
  end
end
