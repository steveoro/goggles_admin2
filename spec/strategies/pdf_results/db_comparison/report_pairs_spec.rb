# frozen_string_literal: true

require 'rails_helper'

# The paired rows of the PDF-against-DB report (plan phase E: read by DataFix::CorrectionGate), on the meeting of
# DbComparisonFixture.
RSpec.describe PdfResults::DbComparison::ReportPairs do
  include DbComparisonFixture
  include DbComparisonLt4

  let!(:fixture) { build_comparison_meeting }
  let(:meeting) { fixture[:meeting] }
  let(:lt4) { comparison_lt4 }

  def compare(data = lt4) = PdfResults::DbComparison.call(lt4: data, meeting_id: meeting.id)

  def pair_of(report, key) = report.pairs.find { |pair| pair[:mir_id] == fixture[:mirs].fetch(key).id }

  describe 'an LT4 agreeing with the DB' do
    subject(:report) { compare }

    it 'lists one pair per paired row, individual results first' do
      expect(report.pairs.size).to eq(report.summary[:individual][:paired] + report.summary[:relays][:paired])
      expect(report.pairs.pluck(:type)).to eq((%w[individual] * 7) + %w[relay])
    end

    it 'gives the PDF identity, the DB id and program, the DB side and how the rows were paired', :aggregate_failures do
      mir = fixture[:mirs][:rossi]
      expect(pair_of(report, :rossi)).to eq(
        type: 'individual', event: '100SL', category: 'M45', gender: 'M', name: 'ROSSI MARIO', year: 1980,
        swimmer_key: 'M|ROSSI|MARIO|1980|NUOTO CLUB ALFA', team: 'NUOTO CLUB ALFA', time: "1'02.30", dsq: false, mir_id: mir.id,
        program_id: mir.meeting_program_id, paired_by: 'identity', differences: [],
        db: { category: 'M45', gender: 'M', session_order: fixture[:session].session_order, time: "1'02.30", team: 'NUOTO CLUB ALFA' }
      )
      expect(pair_of(report, :marangoni)).to include(paired_by: 'prefix', name: 'MARANGONI ALESSANDR')
      expect(pair_of(report, :neri)).to include(time: nil, dsq: true)
    end

    it 'gives the relay its name, event without prefix and MRR id' do
      expect(report.pairs.last).to include(type: 'relay', event: '4X50SL', relay_name: 'NUOTO CLUB ALFA', time: "2'00.00", mrr_id: fixture[:mrr].id,
                                           paired_by: 'identity', differences: [])
    end
  end

  it 'lists the fields that differ on each pair' do
    lt4_row(lt4, :rossi).merge!('category' => 'M50', 'ranking' => 3)
    expect(pair_of(compare, :rossi)[:differences]).to contain_exactly('category', 'rank')
  end

  it 'flags a pair made by the final time' do
    row = lt4_row(lt4, :rossi)
    lt4['swimmers'][row['swimmer']] = lt4['swimmers'][row['swimmer']].merge('lastName' => 'ROSSO')
    expect(pair_of(compare, :rossi)).to include(paired_by: 'time', differences: ['identity'])
  end

  it 'adds the swimmer key to the rows only in the PDF and the session to the rows only in the DB', :aggregate_failures do
    event = lt4['events'].first
    event['results'].delete(lt4_row(lt4, :bianchi))
    lt4['swimmers']['M|BLU|MARCO|1970|NUOTO CLUB ALFA'] = { 'lastName' => 'BLU', 'firstName' => 'MARCO', 'year' => 1970 }
    event['results'] << { 'ranking' => 1, 'swimmer' => 'M|BLU|MARCO|1970|NUOTO CLUB ALFA', 'team' => 'NUOTO CLUB ALFA',
                          'category' => 'M55', 'timing' => "1'20.00", 'disqualified' => false }
    report = compare
    expect(report.only_in_pdf.sole).to include(swimmer_key: 'M|BLU|MARCO|1970|NUOTO CLUB ALFA')
    expect(report.only_in_db.sole).to include(mir_id: fixture[:mirs][:bianchi].id, session_order: fixture[:session].session_order)
    expect(report.pairs.size).to eq(6 + 1)
  end

  it 'keeps the former keys of the JSON report and adds the pairs last' do
    expect(JSON.parse(JSON.generate(compare.to_h)).keys).to eq(%w[meeting summary differences only_in_pdf only_in_db notes pairs])
  end
end
