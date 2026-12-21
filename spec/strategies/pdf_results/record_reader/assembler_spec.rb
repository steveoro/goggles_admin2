# frozen_string_literal: true

require 'rails_helper'

# PdfResults::RecordReader::Assembler: the status of a record (F6 + F3 review minor of 0.20.23: a status read in the
# heat-position cell was dropped without a trace).
RSpec.describe PdfResults::RecordReader::Assembler, type: :strategy do
  # The texts of a FieldSheet (only what the Assembler reads of it).
  let(:sheet_class) do
    Struct.new(:fields) do
      delegate :[], :key?, to: :fields
      def values = fields.transform_values { [] }
      def markers = []
      def unused = []
      def unsettled = nil
    end
  end
  let(:profile) { PdfResults::ProfileRegistry.find('ficr') }
  let(:context) { PdfResults::RecordReader::Context.new }
  let(:name) { "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name.upcase}" }
  let(:laps) { Struct.new(:laps, :flags).new([], []) }

  def result_of(fields)
    described_class.new(sheet: sheet_class.new({ name:, year: '1980' }.merge(fields)), context:, profile:, relay: :no)
                   .result(page: 1, laps:, swimmers: [], words: [], spills: [])
  end

  it 'takes the status printed in the heat-position cell when no other cell prints one and there is no time', :aggregate_failures do
    result = result_of(heat_rank: 'NP')
    expect(result).to have_attributes(status: 'DNS', status_text: 'NP', heat_rank: nil, timing: nil)
    expect(result.flags.map(&:code)).not_to include(:no_timing)
  end

  it 'keeps the status of the rank or time cell first, and a heat position as it is', :aggregate_failures do
    expect(result_of(rank: 'SQ', heat_rank: 'NP')).to have_attributes(status: 'DSQ', status_text: 'SQ')
    expect(result_of(heat_rank: '3', timing: '30.10')).to have_attributes(status: nil, heat_rank: '3', timing: '30.10')
    expect(result_of(heat_rank: 'NP', timing: '30.10')).to have_attributes(status: nil, timing: '30.10')
  end

  # (0.20.45) only where the profile says a status may be printed ('status_in': ficr since 0.20.45, not fin's second POS)
  context 'with a profile whose status_in has no heat_rank' do
    let(:profile) { PdfResults::ProfileRegistry.find('fin') }

    it 'reads no status in the heat-position cell', :aggregate_failures do
      expect(PdfResults::ProfileRegistry.find('ficr').status_fields).to include(:heat_rank)
      expect(profile.status_fields).not_to include(:heat_rank)
      expect(result_of(heat_rank: 'NP')).to have_attributes(status: nil, status_text: nil)
    end
  end
end
