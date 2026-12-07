# frozen_string_literal: true

require 'rails_helper'

# The one outcome rule of a source result row (Import::ResultOutcome): disqualified only when the source states it,
# the printed marker of a no-show kept as the note. The rows below are shaped as the sources write them (see the
# class comment): the PDF extraction ('status'), the FIN crawls (rank token), Microplus (rank, timing and heat
# position tokens), FICR and Go&Swim (explicit flag).
RSpec.describe Import::ResultOutcome do
  def outcome(result, timed: false) = described_class.new(result, timed:)

  describe 'a stated disqualification' do
    it 'is flagged by an explicit flag, keeping the printed reason as the note', :aggregate_failures do
      result = outcome({ 'disqualified' => true, 'disqualification_notes' => '  Partenza   anticipata ' })
      expect(result).to be_disqualified
      expect(result.notes).to eq('Partenza anticipata')
      expect(result).not_to be_out_of_race
    end

    it 'is flagged by a DSQ text or a disqualification code alone, the code kept only then', :aggregate_failures do
      expect(outcome({ 'disqualification_notes' => 'Virata irregolare' })).to be_disqualified
      coded = outcome({ 'disqualification_code' => 'GA', 'ranking' => nil })
      expect(coded).to be_disqualified
      expect(coded.code).to eq('GA')
      expect(outcome({ 'ranking' => '1' }, timed: true).code).to be_nil
    end

    it 'is flagged by a printed DSQ marker (FIN rank, Microplus rank / timing / heat position), with no note of its own', :aggregate_failures do
      fin = outcome({ 'ranking' => 'SQ', 'timing' => '' })
      expect([fin.disqualified?, fin.status, fin.marker, fin.notes]).to eq([true, 'DSQ', 'SQ', nil])
      expect(outcome({ 'ranking' => '3', 'timing' => 'SQ', 'heat_position' => 'SQ' })).to be_disqualified
      expect(outcome({ 'ranking' => 'SQ', 'timing' => 'SQ43.15', 'heat_position' => 'SQ' }, timed: true)).to be_disqualified
      expect(outcome({ 'status' => 'Squal.', 'disqualified' => true })).to be_disqualified
    end

    it 'wins over a no-show marker printed in another field (the most severe marker wins)', :aggregate_failures do
      expect(outcome({ 'ranking' => 'NP', 'timing' => 'SQ', 'heat_position' => 'SQ' })).to have_attributes(disqualified?: true, status: 'DSQ')
      expect(outcome({ 'ranking' => 'SQ', 'timing' => 'NP', 'heat_position' => 'NP' })).to have_attributes(disqualified?: true, status: 'DSQ')
      expect(outcome({ 'ranking' => 'NP', 'timing' => 'NP', 'heat_position' => 'SQ' })).to have_attributes(disqualified?: true, status: 'DSQ')
    end

    it 'keeps a FICR row flagged by its printed cause, and a Go&Swim disqualification', :aggregate_failures do
      expect(outcome({ 'ranking' => nil, 'timing' => nil, 'disqualified' => true })).to have_attributes(disqualified?: true, notes: nil)
      expect(outcome({ 'ranking' => nil, 'timing' => '1:05.30', 'disqualified' => true }, timed: true)).to be_disqualified
    end
  end

  describe 'a retired swimmer (did not finish)' do
    it 'stays disqualified, the marker kept as the note', :aggregate_failures do
      %w[RT RIT Ritirato].each do |marker|
        result = outcome({ 'ranking' => marker, 'timing' => marker })
        expect([result.disqualified?, result.status, result.notes]).to eq([true, 'DNF', marker])
      end
      expect(outcome({ 'status' => 'Rit.', 'disqualified' => false })).to have_attributes(disqualified?: true, notes: 'Rit.')
    end

    it 'gets the "did not finish" disqualification code (GK), unless the source gives a code or the row is a relay', :aggregate_failures do
      gk_id = GogglesDb::DisqualificationCodeType.where(code: 'GK', relay: false).pick(:id)
      expect(gk_id).to be_present
      expect(outcome({ 'ranking' => 'RIT', 'timing' => '' }).code).to eq(gk_id.to_s)
      expect(outcome({ 'ranking' => 'RIT', 'timing' => '', 'disqualification_code' => 'GA' }).code).to eq('GA')
      expect(described_class.new({ 'ranking' => 'RIT', 'timing' => '' }, timed: false, relay: true).code).to be_nil
      # (a stated disqualification, a no-show and a valid row get no such code)
      expect(outcome({ 'ranking' => 'SQ', 'timing' => 'SQ' }).code).to be_nil
      expect(outcome({ 'ranking' => 'NP', 'timing' => '' }).code).to be_nil
    end
  end

  describe 'a swimmer that did not start' do
    it 'is not disqualified, the printed marker kept as the note (FIN, Microplus, PDF)', :aggregate_failures do
      expect(outcome({ 'ranking' => 'NP', 'timing' => '' })).to have_attributes(disqualified?: false, status: 'DNS', notes: 'NP')
      expect(outcome({ 'ranking' => 'NP', 'timing' => 'NP', 'heat_position' => 'NP' })).to have_attributes(disqualified?: false, notes: 'NP')
      expect(outcome({ 'status' => 'Assente', 'disqualified' => false })).to have_attributes(disqualified?: false, notes: 'Assente')
      expect(outcome({ 'status' => 'Ass.', 'disqualified' => false })).to have_attributes(disqualified?: false, notes: 'Ass.')
      expect(outcome({ 'ranking' => 'DNS', 'timing' => 'DNS' })).to have_attributes(disqualified?: false, notes: 'DNS')
    end

    it 'reads the cut-short "Non part" printed in the timing column (legacy PDF scans), whatever the rank says' do
      expect(outcome({ 'ranking' => '7', 'timing' => 'Non part' })).to have_attributes(disqualified?: false, status: 'DNS', notes: 'Non part')
    end

    it 'is neither out of race without a time nor given a code', :aggregate_failures do
      result = outcome({ 'ranking' => 'NP' })
      expect(result).not_to be_out_of_race
      expect(result.code).to be_nil
    end

    it 'is out of race (never ranked, never flagged) when it carries a time anyway', :aggregate_failures do
      result = outcome({ 'ranking' => 'NP', 'timing' => '32.17' }, timed: true)
      expect(result).to have_attributes(disqualified?: false, out_of_race?: true, notes: 'NP')
    end
  end

  describe 'a not-classified row' do
    it 'is not disqualified, the marker kept as the note; with a time it is out of race', :aggregate_failures do
      expect(outcome({ 'status' => 'NC', 'disqualified' => false })).to have_attributes(disqualified?: false, out_of_race?: false, notes: 'NC')
      expect(outcome({ 'ranking' => 'NT', 'timing' => 'NT' })).to have_attributes(disqualified?: false, status: 'NC', notes: 'NT')
      expect(outcome({ 'status' => 'NC', 'timing' => '1:20.00', 'out_of_race' => true }, timed: true)).to have_attributes(
        disqualified?: false, out_of_race?: true, notes: 'NC'
      )
    end
  end

  describe 'a row without a time and without any marker' do
    it 'is not disqualified and has no note (Microplus blank rows, Go&Swim, PDF rows without a status)', :aggregate_failures do
      [{ 'ranking' => '', 'timing' => '' }, { 'ranking' => nil, 'timing' => nil, 'disqualified' => false }, {}].each do |row|
        expect(outcome(row)).to have_attributes(disqualified?: false, out_of_race?: false, notes: nil, status: nil)
      end
    end
  end

  describe 'a non-numeric rank no table knows' do
    it 'stays flagged as before the rule, with no note', :aggregate_failures do
      expect(outcome({ 'ranking' => '*', 'timing' => '' })).to have_attributes(disqualified?: true, status: 'unknown', notes: nil)
      expect(outcome({ 'ranking' => '1°' }, timed: true)).to be_disqualified
    end
  end

  describe 'a valid row' do
    it 'is neither disqualified nor out of race, and has no note', :aggregate_failures do
      result = outcome({ 'ranking' => '2', 'timing' => "1'05.30" }, timed: true)
      expect(result).to have_attributes(disqualified?: false, out_of_race?: false, notes: nil)
      expect(outcome({ 'ranking' => 4, 'timing' => '30.10', 'out_of_race' => true }, timed: true)).to be_out_of_race
    end
  end

  it 'cuts the note to the size of the staging column' do
    expect(outcome({ 'disqualified' => true, 'disqualification_notes' => 'x' * 600 }).notes.size).to eq(described_class::NOTES_LIMIT)
  end
end
