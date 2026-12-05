# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::LapSolver, type: :strategy do
  def candidates(pairs) = pairs.map { |text, length| described_class::Candidate.new(text:, length:) }

  def laps_of(outcome) = outcome.laps.map { |lap| [lap.length, lap.timing, lap.delta, lap.solved] }

  def codes_of(outcome) = outcome.flags.map(&:code)

  # Calvino p1, GUARDASCIONE Vincenzo, 400 m: cumulatives on the anchor row, deltas on the row below (under the next
  # lap label), the last delta under the final time.
  let(:calvino_cumulative) { candidates([["1'08.08", 100], ["2'20.38", 200], ["3'32.95", 300]]) }
  let(:calvino_deltas) { candidates([["1'12.30", 200], ["1'12.57", 300], ["1'10.43", 400]]) }

  context 'with consistent laps' do
    subject(:outcome) do
      described_class.call(cumulative: calvino_cumulative, deltas: calvino_deltas, final: "4'43.38", event_length: 400)
    end

    it 'gives every lap but the final distance, solved, with no flags' do
      expect(laps_of(outcome)).to eq(
        [[100, "1'08.08", "1'08.08", true], [200, "2'20.38", "1'12.30", true], [300, "3'32.95", "1'12.57", true]]
      )
      expect(outcome.flags).to be_empty
    end
  end

  context 'with one lap missing' do
    subject(:outcome) do
      described_class.call(cumulative: calvino_cumulative.values_at(0, 2), deltas: calvino_deltas, final: "4'43.38", event_length: 400)
    end

    it 'keeps the printed delta of the missing lap (no timing), leaves the next lap unsolved and flags the hole' do
      expect(laps_of(outcome)).to eq(
        [[100, "1'08.08", "1'08.08", true], [200, nil, "1'12.30", false], [300, "3'32.95", "1'12.57", false]]
      )
      expect(codes_of(outcome)).to eq([:lap_missing])
      expect(outcome.flags.first.to_h).to include(page: nil, severity: :warn, message: 'no lap time printed for 200 m')
    end
  end

  context 'with a junk delta' do
    subject(:outcome) do
      deltas = candidates([["1'12.3O", 200], ["1'19.57", 300], ["1'10.43", 400]])
      described_class.call(cumulative: calvino_cumulative, deltas:, final: "4'43.38", event_length: 400)
    end

    it 'flags the token that is not a timing and the delta that does not add up, never guessing them away' do
      expect(laps_of(outcome)).to eq(
        [[100, "1'08.08", "1'08.08", true], [200, "2'20.38", nil, false], [300, "3'32.95", "1'19.57", false]]
      )
      expect(codes_of(outcome)).to contain_exactly(:lap_token, :lap_mismatch)
      expect(outcome.flags.map(&:message)).to include("not a timing: 1'12.3O", "delta 1'19.57 does not add up for 300 m (expected 1'12.57)")
    end
  end

  context 'with an unlabelled extra column' do
    it 'recognises the delta of the final lap by arithmetic (Calvino 200 m: 100 m cumulative, then the last 100 m)' do
      outcome = described_class.call(cumulative: candidates([["1'03.79", 100]]), unassigned: candidates([["1'06.78"]]),
                                     final: "2'10.57", event_length: 200)
      expect(laps_of(outcome)).to eq([[100, "1'03.79", "1'03.79", true]])
      expect(outcome.flags).to be_empty
    end

    it 'sorts unlabelled cumulatives from deltas and spreads the lengths over the event (laps printed with no labels)' do
      outcome = described_class.call(
        unassigned: candidates([["1'22.79"], ["2'53.44"], ["4'22.13"]]), deltas: candidates([["1'30.65"], ["1'28.69"], ["1'24.78"]]),
        final: "5'46.91", event_length: 400
      )
      expect(laps_of(outcome)).to eq(
        [[100, "1'22.79", "1'22.79", true], [200, "2'53.44", "1'30.65", true], [300, "4'22.13", "1'28.69", true]]
      )
      expect(outcome.flags).to be_empty
    end

    it 'checks the deltas by position when no length is known at all' do
      outcome = described_class.call(unassigned: candidates([["1'22.79"], ["2'53.44"]]), deltas: candidates([["1'30.65"]]), final: "4'00.00")
      expect(laps_of(outcome)).to eq([[nil, "1'22.79", "1'22.79", true], [nil, "2'53.44", "1'30.65", true]])
      expect(codes_of(outcome)).to eq([:lap_lengths])
    end
  end

  context 'with relay legs (Sardinia: leg time and relay time on each swimmer row)' do
    it 'solves the legs and drops the last one (the final time)' do
      cumulative = candidates([['34.01', 50], ["1'06.57", 100], ["1'38.84", 150], ["2'04.95", 200]])
      deltas = candidates([['34.01', 50], ['32.56', 100], ['32.27', 150], ['26.11', 200]])
      outcome = described_class.call(cumulative:, deltas:, final: "2'04.95", event_length: 200)
      expect(laps_of(outcome)).to eq([[50, '34.01', '34.01', true], [100, "1'06.57", '32.56', true], [150, "1'38.84", '32.27', true]])
      expect(outcome.flags).to be_empty
    end
  end

  context 'with inconsistent sequences' do
    it 'flags cumulatives going backwards' do
      outcome = described_class.call(cumulative: candidates([["1'10.00", 100], ["1'05.00", 200]]), final: "3'00.00", event_length: 300)
      expect(codes_of(outcome)).to include(:lap_order)
    end

    it 'flags lengths that cannot be spread over the event' do
      outcome = described_class.call(unassigned: candidates([["1'00.00"], ["2'00.00"]]), final: "4'00.00", event_length: 400)
      expect(outcome.laps.map(&:length)).to eq([nil, nil])
      expect(codes_of(outcome)).to eq([:lap_lengths])
    end
  end

  context 'with deltas only' do
    it 'gives laps with no timing, solved when the deltas add up to the final time' do
      outcome = described_class.call(deltas: candidates([['30.00'], ['31.00'], ['32.00'], ['33.00']]), final: "2'06.00", event_length: 200)
      expect(laps_of(outcome)).to eq([[50, nil, '30.00', true], [100, nil, '31.00', true], [150, nil, '32.00', true]])
    end
  end
end
