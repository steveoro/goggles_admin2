# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::DbComparison do
  include DbComparisonFixture
  include DbComparisonLt4

  let!(:fixture) { build_comparison_meeting }
  let(:meeting) { fixture[:meeting] }
  let(:lt4) { comparison_lt4 }

  def compare(data = lt4) = described_class.call(lt4: data, meeting_id: meeting.id)

  def diffs(report, field) = report.differences.select { |diff| diff[:field] == field }

  def mir_id(key) = fixture[:mirs].fetch(key).id

  describe 'an LT4 agreeing with the DB' do
    subject(:report) { compare }

    it 'pairs every row and reports no difference' do
      expect(report.differences).to be_empty
      expect(report.summary[:individual]).to include(pdf: 7, db: 7, paired: 7, paired_by_time: 0, only_pdf: 0, only_db: 0)
      expect(report.summary[:relays]).to include(pdf: 1, db: 1, paired: 1, only_pdf: 0, only_db: 0)
      expect(report.only_in_pdf).to be_empty
      expect(report.only_in_db).to be_empty
    end

    it 'counts the compared fields and items' do
      expect(report.summary[:fields][:category]).to include(compared: 8, equal: 8, different: 0)
      expect(report.summary[:fields][:standard_points]).to include(compared: 0, not_compared: 8)
      expect(report.summary[:items][:laps]).to include(compared: 4, equal: 4)
      expect(report.summary[:items][:relay_swimmers]).to include(compared: 4, equal: 4)
      expect(report.summary[:items][:relay_legs]).to include(compared: 4, equal: 4)
    end

    it 'pairs names cut or shortened by the PDF by prefix, without an identity difference' do
      expect(report.summary[:individual][:paired_by_name_prefix]).to eq(2)
      expect(diffs(report, :identity)).to be_empty
    end

    it 'never writes to the DB' do
      statements = primary_db_statements { compare }
      expect(statements).not_to be_empty
      expect(statements.grep(HealthSpecHelpers::WRITE_SQL_REGEXP)).to be_empty
    end

    it 'also reads the LT4 from a file' do
      path = Rails.root.join('tmp', "db_comparison_spec_#{Process.pid}.json")
      File.write(path, JSON.generate(lt4))
      expect(described_class.call(lt4_path: path.to_s, meeting_id: meeting.id).differences).to be_empty
    ensure
      FileUtils.rm_f(path)
    end
  end

  it 'reports a category one step off with both codes and the MIR id' do
    lt4_row(lt4, :rossi)['category'] = 'M50'
    diff = diffs(compare, :category).sole
    expect(diff).to include(kind: 'difference', type: 'individual', event: '100SL', gender: 'M', name: 'ROSSI MARIO', year: 1980,
                            team: 'NUOTO CLUB ALFA', category_pdf: 'M50', category_db: 'M45', pdf: 'M50', db: 'M45', mir_id: mir_id(:rossi))
  end

  it 'reports a rank off by one' do
    lt4_row(lt4, :bianchi)['ranking'] = 3
    expect(diffs(compare, :rank).sole).to include(pdf: 3, db: 2, mir_id: mir_id(:bianchi))
  end

  it 'reports a different final time' do
    lt4_row(lt4, :rossi)['timing'] = "1'02.40"
    expect(diffs(compare, :timing).sole).to include(pdf: "1'02.40", db: "1'02.30", mir_id: mir_id(:rossi))
  end

  it 'reports a different DSQ flag, and a DSQ label the DB lacks as a note' do
    row = lt4_row(lt4, :bianchi)
    row['disqualified'] = true
    row['disqualification_notes'] = 'Partenza anticipata'
    row.delete('ranking')
    report = compare
    expect(diffs(report, :disqualified).sole).to include(pdf: true, db: false, kind: 'difference')
    expect(diffs(report, :dsq_notes).sole).to include(pdf: 'Partenza anticipata', db: nil, kind: 'note')
    expect(diffs(report, :rank).sole).to include(pdf: nil, db: 2)
  end

  it 'pairs an NP row without a time by name and year; the DSQ flag of the DB is a difference the re-import corrects' do
    lt4_row(lt4, :neri).merge!('disqualified' => false, 'status' => 'NP')
    report = compare
    expect(report.summary[:individual][:only_pdf]).to eq(0)
    diff = diffs(report, :disqualified).sole
    expect(diff).to include(pdf: false, db: true, mir_id: mir_id(:neri), kind: 'difference')
    expect(diff[:hint]).to be_nil
    expect(diffs(report, :timing)).to be_empty
  end

  it 'pairs two rows printed with the same name and year by team and time, not by order' do
    event = lt4['events'].find { |ev| ev['eventCode'] == '100SL' && ev['eventGender'] == 'F' }
    event['results'].reverse!
    lt4_row(lt4, :verdi_beta).merge!('category' => 'M45', 'ranking' => 2)
    report = compare
    expect(diffs(report, :category).sole).to include(name: 'VERDI ANNA', team: 'NUOTO CLUB BETA', pdf: 'M45', db: 'M40', mir_id: mir_id(:verdi_beta))
    expect(diffs(report, :rank).sole).to include(pdf: 2, db: 1, mir_id: mir_id(:verdi_beta))
    expect(diffs(report, :timing)).to be_empty
  end

  it 'lists the rows only in the PDF and only in the DB' do
    event = lt4['events'].first
    event['results'].delete(lt4_row(lt4, :bianchi))
    lt4['swimmers']['M|BLU|MARCO|1970|NUOTO CLUB ALFA'] = { 'lastName' => 'BLU', 'firstName' => 'MARCO', 'year' => 1970 }
    event['results'] << { 'ranking' => 1, 'swimmer' => 'M|BLU|MARCO|1970|NUOTO CLUB ALFA', 'team' => 'NUOTO CLUB ALFA',
                          'category' => 'M55', 'timing' => "1'20.00", 'disqualified' => false }
    report = compare
    expect(report.only_in_pdf.sole).to include(type: 'individual', event: '100SL', name: 'BLU MARCO', year: 1970, time: "1'20.00", category: 'M55')
    expect(report.only_in_db.sole).to include(name: 'BIANCHI LUCA', year: 1979, category: 'M45', time: "1'03.00", mir_id: mir_id(:bianchi))
    expect(report.summary[:individual]).to include(pdf: 7, db: 7, paired: 6, only_pdf: 1, only_db: 1)
  end

  it 'pairs by final time what the names cannot pair, and flags it' do
    row = lt4_row(lt4, :rossi)
    lt4['swimmers'][row['swimmer']] = lt4['swimmers'][row['swimmer']].merge('lastName' => 'ROSSO')
    report = compare
    expect(report.summary[:individual]).to include(paired: 7, paired_by_time: 1, only_pdf: 0)
    expect(diffs(report, :identity).sole).to include(paired_by: 'time', pdf: 'ROSSO MARIO 1980', db: 'ROSSI MARIO 1980', mir_id: mir_id(:rossi))
  end

  it 'summarises the lap differences of a result in one row' do
    lt4_row(lt4, :gialli)['laps'] = [{ 'distance' => '50m', 'timing' => '30.00' }, { 'distance' => '100m', 'timing' => "1'02.50" }]
    report = compare
    diff = diffs(report, :laps).sole
    laps = fixture[:laps][:gialli]
    expect(diff).to include(mir_id: mir_id(:gialli), pdf: 2, db: 3)
    expect(diff[:details]).to eq([{ distance: 100, pdf: "1'02.50", db: "1'02.00", lap_id: laps[1].id }, { distance: 150, db: "1'35.00", lap_id: laps[2].id }])
    expect(report.summary[:items][:laps]).to include(compared: 3, equal: 2, different: 1, only_db: 1)
  end

  it 'reports a different relay leg time and two swapped relay swimmers' do
    legs = lt4_row(lt4, :relay)['laps']
    legs[1]['delta'] = '31.50'
    legs[2]['swimmer'], legs[3]['swimmer'] = legs[3]['swimmer'], legs[2]['swimmer']
    report = compare
    members = diffs(report, :relay_swimmers).sole
    expect(members).to include(type: 'relay', mrr_id: fixture[:mrr].id, hint: 'the same swimmers in another order')
    expect(members[:details].pluck(:order, :pdf, :db)).to eq([[3, 'GIALLI LUCA 1990', 'NERI PAOLO 1985'], [4, 'NERI PAOLO 1985', 'GIALLI LUCA 1990']])
    expect(diffs(report, :relay_legs).sole[:details].sole).to include(order: 2, pdf: '31.50', db: '31.00')
  end

  it 'does not compare the ranks of an event marked "ranks": "event"' do
    lt4['events'].first['ranks'] = 'event'
    lt4['events'].first['results'].each { |row| row.delete('ranking') }
    report = compare
    expect(diffs(report, :rank)).to be_empty
    expect(report.summary[:rank_scopes]).to eq('100SL M' => 'event')
    expect(report.summary[:fields][:rank][:not_compared]).to eq(4)
    expect(report.notes.join).to include('ranks not compared in 1 event(s)', '100SL M (event)')
  end

  it 'checks that the LT4 is the meeting compared' do
    lt4['dates'] = (meeting.header_date + 1.day).to_s
    report = compare
    expect(report.meeting).to include(id: meeting.id, check: 'mismatch')
    expect(report.notes.first).to start_with('WARNING: the LT4 does not look like this meeting')
    lt4['dates'] = meeting.header_date.to_s
    expect(compare.meeting[:check]).to eq('ok')
  end

  it 'refuses an unknown meeting and an unreadable LT4' do
    expect { described_class.call(lt4:, meeting_id: 0) }.to raise_error(described_class::Error, /meeting 0 not found/)
    expect { described_class.call(lt4: { 'x' => 1 }, meeting_id: meeting.id) }.to raise_error(described_class::Error, /no events/)
    expect { described_class.call(lt4_path: '/nonexistent.json', meeting_id: meeting.id) }.to raise_error(described_class::Error, /not found/)
  end

  describe 'the text of the report (Formatter)' do
    it 'prints the summary tables, the differences by field and the one-sided rows' do
      lt4_row(lt4, :rossi)['category'] = 'M50'
      text = described_class::Formatter.call(compare, limit: 5)
      expect(text).to include("Meeting: #{meeting.id}", 'Individual results', 'Relays', 'category', 'Differences: 1 (1 differences, 0 notes)')
      expect(text).to include("100SL M M50/M45 | ROSSI MARIO 1980 | NUOTO CLUB ALFA | PDF \"M50\" / DB \"M45\" | mir #{mir_id(:rossi)}")
      expect(text).to include('Only in the PDF: 0', 'Only in the DB: 0')
    end
  end
end
