# frozen_string_literal: true

require 'rails_helper'

# The PDF side of the comparison is the outcome Data-Fix stores (Import::ResultOutcome), so the report shows what a
# re-import corrects: a no-show stored as disqualified is a real difference (no hint explains it away), its printed
# marker a note; a retired swimmer stays disqualified on both sides. Meeting: DbComparisonFixture ('neri': stored
# disqualified, without a time); LT4: DbComparisonLt4.
RSpec.describe PdfResults::DbComparison do
  include DbComparisonFixture
  include DbComparisonLt4

  let!(:fixture) { build_comparison_meeting }
  let(:meeting) { fixture[:meeting] }
  let(:lt4) { comparison_lt4 }

  def compare(data = lt4) = described_class.call(lt4: data, meeting_id: meeting.id)

  def diffs(report, field) = report.differences.select { |diff| diff[:field] == field }

  def neri_id = fixture[:mirs].fetch(:neri).id

  it "reports a PDF 'Assente' over a stored DSQ as a DSQ difference and the marker as a note", :aggregate_failures do
    lt4_row(lt4, :neri).merge!('disqualified' => false, 'status' => 'Assente')
    report = compare
    flag = diffs(report, :disqualified).sole
    expect(flag).to include(pdf: false, db: true, mir_id: neri_id, kind: 'difference')
    expect(flag[:hint]).to be_nil
    expect(diffs(report, :dsq_notes).sole).to include(pdf: 'Assente', db: nil, kind: 'note', mir_id: neri_id)
  end

  it 'reports no DSQ difference once the DB stores the no-show unflagged with its marker', :aggregate_failures do
    lt4_row(lt4, :neri).merge!('disqualified' => false, 'status' => 'NP')
    GogglesDb::MeetingIndividualResult.where(id: neri_id).update_all(disqualified: false, disqualification_notes: 'NP') # rubocop:disable Rails/SkipsModelValidations
    report = compare
    expect(diffs(report, :disqualified)).to be_empty
    expect(diffs(report, :dsq_notes)).to be_empty
  end

  it 'keeps a retired swimmer disqualified on the PDF side (no DSQ difference with a stored DSQ)', :aggregate_failures do
    lt4_row(lt4, :neri).merge!('disqualified' => false, 'status' => 'RT')
    report = compare
    expect(diffs(report, :disqualified)).to be_empty
    expect(diffs(report, :dsq_notes).sole).to include(pdf: 'RT', db: nil, kind: 'note')
  end

  it 'reports a timeless PDF row without any marker as not disqualified, without a note', :aggregate_failures do
    lt4_row(lt4, :neri)['disqualified'] = false
    report = compare
    expect(diffs(report, :disqualified).sole).to include(pdf: false, db: true)
    expect(diffs(report, :dsq_notes)).to be_empty
  end
end
