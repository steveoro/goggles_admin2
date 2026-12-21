# frozen_string_literal: true

require 'rails_helper'

# pdf_results:compare_crawl (T2 of docs/plans/pdf-reader-track-plan.md): a PDF LT4 against a crawl LT4 of the same
# meeting, on PdfResults::Scoring (the PDF the candidate, the crawl the truth).
RSpec.describe PdfResults::CrawlComparison do
  let(:names) { Array.new(3) { "#{FFaker::NameIT.last_name.upcase}|#{FFaker::NameIT.first_name.upcase}" } }
  let(:older) { "F|#{names[0]}|1960|TEAM A" }
  let(:missing) { "F|#{names[1]}|1952|TEAM B" }
  let(:laps_man) { "M|#{names[2]}|1990|TEAM C" }
  let(:lap) { [{ 'distance' => '100m', 'timing' => "1'10.00" }] }
  # The PDF files the 1500 m per gender, ranks and categories printed; the crawl one mixed event, no ranks, one
  # category one band younger, one swimmer missing and one time a hundredth off.
  let(:pdf_lt4) do
    { 'events' => [event('F', row(older, "20'00.00", rank: 1, category: 'M65'), row(missing, "34'01.67", rank: 1, category: 'M70')),
                   event('M', row(laps_man, "18'00.00", rank: 1, category: 'M35', laps: lap))] }
  end
  let(:crawl_lt4) do
    { 'events' => [event('X', row(older, "20'00.00", rank: nil, category: 'M60'), row(laps_man, "18'00.01", rank: nil, category: 'M35', laps: lap))] }
  end
  let(:report) { described_class.call(pdf_lt4, crawl_lt4) }

  def row(key, timing, rank:, category:, laps: [])
    { 'swimmer' => key, 'team' => key.split('|').last, 'timing' => timing, 'ranking' => rank, 'category' => category,
      'disqualified' => false, 'laps' => laps }
  end

  def event(gender, *results)
    { 'eventCode' => '1500SL', 'eventGender' => gender, 'eventLength' => '1500', 'eventStroke' => 'SL', 'relay' => false,
      'results' => results }
  end

  it 'counts the rows of each side and the pairs', :aggregate_failures do
    expect(report.rows['Individual results']).to eq(pdf: 3, crawl: 2, paired: 2, only_pdf: 1, only_crawl: 0)
    expect(report.rows['Relays']).to eq(pdf: 0, crawl: 0, paired: 0, only_pdf: 0, only_crawl: 0)
    expect(report.only_pdf.join).to include(names[1].tr('|', ' '))
    expect(report.only_crawl).to be_empty
  end

  it 'compares each field of the pairs, counting the values the crawl leaves empty', :aggregate_failures do
    expect(report.fields['category']).to eq(compared: 2, equal: 1, different: 1, pdf_empty: 0, crawl_empty: 0)
    expect(report.fields['time']).to eq(compared: 2, equal: 1, different: 1, pdf_empty: 0, crawl_empty: 0)
    expect(report.fields['rank']).to eq(compared: 0, equal: 0, different: 0, pdf_empty: 0, crawl_empty: 2)
    expect(report.fields['laps']).to eq(compared: 1, equal: 1, different: 0, pdf_empty: 0, crawl_empty: 0)
  end

  it 'lists the differences by field, times as printed', :aggregate_failures do
    category = report.differences.find { |diff| diff[:field] == 'category' }
    expect(category).to include(pdf: 'M65', crawl: 'M60')
    expect(category[:who]).to include(names[0].tr('|', ' '))
    expect(report.differences.find { |diff| diff[:field] == 'time' }).to include(pdf: "18'00.00", crawl: "18'00.01")
    expect(report.differences.pluck(:field)).to contain_exactly('category', 'time')
  end

  it 'notes a field the crawl leaves empty in every pair and the event genders that differ' do
    expect(report.notes).to contain_exactly('rank: the crawl has none in any pair (the PDF has one in 2)', '1500SL: PDF F, M / crawl X')
  end

  # A FICR riepilogo prints no category rank and no gender: the pairs where only the crawl has a value are no
  # differences.
  it 'counts apart the values the PDF leaves empty, out of the differences', :aggregate_failures do
    pdf_lt4['events'].each { |event| event['results'].each { |result| result['ranking'] = nil } }
    crawl_lt4['events'].first['results'].each_with_index { |result, index| result['ranking'] = index + 1 }
    pdf_lt4['events'].last['results'].first['laps'] = []
    expect(report.fields['rank']).to eq(compared: 0, equal: 0, different: 0, pdf_empty: 2, crawl_empty: 0)
    expect(report.fields['laps']).to eq(compared: 0, equal: 0, different: 0, pdf_empty: 1, crawl_empty: 0)
    expect(report.differences.pluck(:field)).to contain_exactly('category', 'time')
    expect(report.notes).to include('rank: the PDF has none in any pair (the crawl has one in 2)')
    # (0.20.45) laps count laps, not pairs
    expect(report.notes).to include('laps: the PDF has none in any pair (the crawl has 1 lap)')
    expect(described_class::Formatter.call(report)).to include('PDF empty')
  end

  it 'formats the report in the compare_db style', :aggregate_failures do
    text = described_class::Formatter.call(report)
    expect(text).to include('Individual results', 'Crawl empty', 'Notes:', '  - 1500SL: PDF F, M / crawl X')
    expect(text).to include('category: 1', %(PDF "M65" / crawl "M60"), %(time: 1), %(PDF "18'00.00" / crawl "18'00.01"))
    expect(text).to include('Only in the PDF: 1', 'Only in the crawl: 0')
  end

  it 'cuts each list to its limit' do
    text = described_class::Formatter.call(report, limit: 0)
    expect(text).to include('Only in the PDF: 1 (first 0)')
  end

  describe 'event genders' do
    it 'leaves out the events without results and the genders a side does not print' do
      pdf_lt4['events'] = [event('', row(older, "20'00.00", rank: 1, category: 'M65')), event('M')]
      crawl_lt4['events'] = [event('F', row(older, "20'00.00", rank: nil, category: 'M65')), event('X')]
      expect(report.notes.grep(/1500SL/)).to be_empty
    end

    it 'still notes a code whose printed genders differ' do
      pdf_lt4['events'] << event('M')
      expect(report.notes).to include('1500SL: PDF F, M / crawl X')
    end
  end

  it 'counts a lap only the PDF has as a lap the crawl leaves empty', :aggregate_failures do
    pdf_lt4['events'].last['results'].first['laps'] = [{ 'distance' => '50m', 'timing' => '33.00' }, *lap]
    expect(report.fields['laps']).to eq(compared: 1, equal: 1, different: 0, pdf_empty: 0, crawl_empty: 1)
  end

  describe 'names' do
    let(:last) { FFaker::NameIT.last_name.upcase }
    let(:short_last) { Array.new(50) { FFaker::NameIT.last_name.upcase }.find { |name| name.length <= 6 } || 'RE' }
    let(:first) { Array.new(50) { FFaker::NameIT.first_name.upcase }.find { |name| name.length >= 5 } || 'GIUSEPPE' }
    let(:second) { FFaker::NameIT.first_name.upcase }
    # A FICR cut in the middle of a word (15+ characters), a cut on a word boundary, a short cut inside a word.
    let(:long_first) { "#{first} #{second}XY" }
    let(:pairs) do
      [[last, long_first[0..-3], long_first, 1971], [last, first, "#{first} #{second}", 1972], [short_last, first[0, 3], first, 1973]]
    end

    before(:each) do
      pdf_rows = pairs.map { |(surname, cut, _full, year)| row("M|#{surname}|#{cut}|#{year}|TEAM N", '30.00', rank: 1, category: 'M50') }
      crawl_rows = pairs.map { |(surname, _cut, full, year)| row("M|#{surname}|#{full}|#{year}|TEAM N", '30.00', rank: 1, category: 'M50') }
      pdf_lt4['events'] = [event('M', *pdf_rows).merge('eventCode' => '50SL')]
      crawl_lt4['events'] = [event('M', *crawl_rows).merge('eventCode' => '50SL')]
    end

    it 'compares them as compare_db does: a cut of 15+ characters or on a word boundary is the same name', :aggregate_failures do
      expect(report.fields['name']).to eq(compared: 3, equal: 2, different: 1, pdf_empty: 0, crawl_empty: 0)
      # (the names are compared folded: accents and punctuation out, as FFaker's "CASÀ" showed)
      expect(report.differences.select { |diff| diff[:field] == 'name' }.pluck(:pdf))
        .to eq([PdfResults::DbComparison::Names.norm("#{short_last} #{first[0, 3]}")])
    end
  end

  it 'prints a relay time and a lap that differ', :aggregate_failures do
    relay = ->(timing) { { 'relay' => true, 'team' => 'TEAM R', 'relay_name' => 'TEAM R', 'timing' => timing, 'category' => '160-199' } }
    pdf_lt4['events'] << event('M', relay.call("2'00.00")).merge('eventCode' => '4X50SL', 'relay' => true)
    crawl_lt4['events'] << event('M', relay.call("2'00.50")).merge('eventCode' => '4X50SL', 'relay' => true)
    crawl_lt4['events'].first['results'].last['laps'] = [{ 'distance' => '100m', 'timing' => "1'10.50" }]
    text = described_class::Formatter.call(report)
    expect(report.rows['Relays']).to eq(pdf: 1, crawl: 1, paired: 1, only_pdf: 0, only_crawl: 0)
    expect(text).to include('relay time: 1', %(| PDF "2'00.00" / crawl "2'00.50"))
    expect(text).to include('laps: 1', %(| lap 100: PDF "1'10.00" / crawl "1'10.50"))
  end

  describe '.results?' do
    it 'tells whether an LT4 holds a result, relays included' do
      expect(described_class.results?(pdf_lt4)).to be(true)
      expect(described_class.results?('events' => [event('M', { 'relay' => true, 'team' => 'TEAM R', 'timing' => '2.00' })])).to be(true)
      expect(described_class.results?('events' => [event('M')])).to be(false)
      expect(described_class.results?('layoutType' => 2, 'sections' => [{ 'rows' => [{}] }])).to be(false)
    end
  end

  # (0.20.50) 0.20.45 changed the laps note ("N lap lines" instead of "one in N"): the Step 1 cards cached before compare
  # again (DataFix::CrawlComparisonSummary keys its cache on the version)
  it 'raises the report version for the laps note of 0.20.45' do
    expect(described_class::REPORT_VERSION).to eq(3)
  end
end
