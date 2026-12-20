# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Regress::Formatter, type: :strategy do
  let(:name) { "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name}" }
  let(:row) do
    { 'event' => '100SL', 'gender' => 'M', 'category' => 'M45', 'rank' => 1, 'name' => name, 'year' => 1978, 'team' => 'Team A',
      'timing' => "1'02.34", 'disqualified' => false }
  end
  let(:copy) { row.merge('rank' => 2) }

  def summary(rows:, flags: {}, status: 'ok', **top)
    { 'status' => status, 'profile' => 'fin', 'profile_version' => 4,
      'counts' => { 'events' => 1, 'results' => rows.size, 'relays' => 0, 'errors' => 0, 'warnings' => 0 },
      'flags' => flags, 'rows' => rows }.merge(top.transform_keys(&:to_s))
  end

  describe '.season_line' do
    it 'sums up a season: PDFs read, unchanged, changed, new, gone, and those not read (no profile, failed)' do
      same = summary(rows: [row])
      current = { 'a.pdf' => same, 'b.pdf' => summary(rows: []), 'c.pdf' => summary(rows: [row]),
                  'd.pdf' => { 'status' => 'failed', 'message' => 'boom', 'rows' => [] },
                  'f.pdf' => { 'status' => 'no_profile', 'message' => 'no layout profile', 'rows' => [] } }
      results = {
        'a.pdf' => PdfResults::Regress::Diff.call(same, same),
        'b.pdf' => PdfResults::Regress::Diff.call(same, current['b.pdf']),
        'c.pdf' => PdfResults::Regress::Diff.call(nil, current['c.pdf']),
        'd.pdf' => PdfResults::Regress::Diff.call(current['d.pdf'], current['d.pdf']),
        'e.pdf' => PdfResults::Regress::Diff.call(same, nil),
        'f.pdf' => PdfResults::Regress::Diff.call(current['f.pdf'], current['f.pdf'])
      }
      expect(described_class.season_line(242, results, current))
        .to eq('Season 242: 5 PDFs - 3 unchanged, 1 changed, 1 new, 1 gone; not read: 1 no profile, 1 failed')
    end
  end

  describe '.pdf_block' do
    it 'prints the header, flag and count changes, the changed pairs and the removed rows, cut at limit', :aggregate_failures do
      before = summary(rows: [row, row, copy], flags: { 'duplicate_swim' => 509 })
      after = summary(rows: [row.merge('team' => 'Team B')], flags: {}, profile_version: 5)
      text = described_class.pdf_block('x-res.pdf', PdfResults::Regress::Diff.call(before, after), limit: 1)
      expect(text).to start_with('x-res.pdf (changed): profile_version 4 → 5')
      expect(text).to include('  flags: duplicate_swim 509 → 0', '  counts: results 3 → 1',
                              '  changed team (1):', "    100SL M M45 #{name} 1978: team Team A → Team B",
                              '  removed (2):', "    100SL M M45 1 #{name} 1978 Team A 1'02.34", '    … 1 more')
      expect(text).not_to include('added (')
    end

    it 'prints one line for a PDF new or gone' do
      expect(described_class.pdf_block('n.pdf', PdfResults::Regress::Diff.call(nil, summary(rows: [row])), limit: 5))
        .to eq('n.pdf (new): 1 rows')
      expect(described_class.pdf_block('g.pdf', PdfResults::Regress::Diff.call(summary(rows: [row, row]), nil), limit: 5))
        .to eq('g.pdf (gone): 2 rows')
    end

    it 'prints the status and the message of a new PDF not read' do
      failed = { 'status' => 'failed', 'message' => 'damaged', 'rows' => [] }
      unmatched = { 'status' => 'no_profile', 'message' => 'no layout profile matches', 'rows' => [] }
      expect(described_class.pdf_block('f.pdf', PdfResults::Regress::Diff.call(nil, failed), limit: 5)).to eq('f.pdf (new): failed - damaged')
      expect(described_class.pdf_block('u.pdf', PdfResults::Regress::Diff.call(nil, unmatched), limit: 5))
        .to eq('u.pdf (new): no_profile - no layout profile matches')
    end
  end

  describe '.progress_line' do
    it 'tells the status, profile and result count of a PDF just read, or why it failed' do
      expect(described_class.progress_line(3, 120, 'x.pdf', summary(rows: [row, row])))
        .to eq('[3/120] x.pdf: ok fin v4, 2 results')
      expect(described_class.progress_line(4, 120, 'y.pdf', { 'status' => 'no_profile', 'message' => 'no layout', 'rows' => [] }))
        .to eq('[4/120] y.pdf: no_profile - no layout')
    end
  end
end
