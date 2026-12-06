# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Fix::StoredNoShows do
  describe '.note_outcome' do
    it 'reads the no-show markers as DNS through PdfResults::Tokens, plus the cut-short "Non part"' do
      ['NP', 'N.P.', 'np', ' NP - ', 'Assente', 'ASSENTE', 'ASS', 'Non partito', 'Non partiti', 'Non part', 'DNS', '(NP)'].each do |note|
        expect(described_class.note_outcome(note)).to eq('DNS'), note
        expect(described_class.no_show_note?(note)).to be(true), note
      end
    end

    it 'keeps retired, disqualified and free-text notes apart, and an empty note is nothing' do
      expect(%w[Ritirato Ritirata RIT RT DNF].map { |note| described_class.note_outcome(note) }.uniq).to eq(['DNF'])
      expect(%w[SQU SQ DSQ].map { |note| described_class.note_outcome(note) }.uniq).to eq(['DSQ'])
      [': Falsa partenza', 'Squalif. Falsa partenza', 'Arrivo irregolare', 'Non partenza', 'Passato', '', '  ', nil].each do |note|
        expect(described_class.note_outcome(note)).to be_nil, note.inspect
        expect(described_class.no_show_note?(note)).to be(false), note.inspect
      end
    end
  end

  describe '#call' do
    let(:meeting) { FactoryBot.create(:meeting) }

    it 'sorts out the flagged timeless rows of the meetings, and nothing before #call' do
      program = health_individual_program(meeting)
      common = { meeting_program: program, minutes: 0, seconds: 0, hundredths: 0, disqualified: true, disqualification_code_type: nil }
      no_show = FactoryBot.create(:meeting_individual_result, **common, disqualification_notes: 'Assente')
      retired = FactoryBot.create(:meeting_individual_result, **common, disqualification_notes: 'RIT')
      FactoryBot.create(:meeting_individual_result, **common, disqualification_notes: 'Assente', disqualified: false)

      scan = described_class.new(meetings: [meeting])
      expect([scan.rows, scan.to_unflag, scan.statements]).to all(be_empty)
      expect(scan.call).to be(scan)
      expect(scan.to_unflag.map(&:id)).to eq([no_show.id])
      expect(scan.left_flagged.transform_values { |rows| rows.map(&:id) })
        .to eq('has_code' => [], 'retired' => [retired.id], 'other_notes' => [], 'no_note' => [])
      expect(scan.statements.first).to eq("-- Meeting #{meeting.id} '#{meeting.description.squish}': 1 individual, 0 relay")
      expect(scan.statements.second).to start_with('UPDATE `meeting_individual_results` SET `disqualified` = 0, `rank` = 0, `updated_at` = NOW() ' \
                                                   "WHERE `id` IN (#{no_show.id}) AND `disqualified` = 1")
      expect(scan.statements.second).to end_with("`disqualification_notes` = 'Assente';")
    end
  end
end
