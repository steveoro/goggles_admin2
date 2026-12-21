# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Validation, type: :strategy do
  include PdfRecordsHelpers

  let(:meeting) { PdfResults::Records::Meeting.new(name: 'Trofeo di Prova', date: '15 marzo 2025', place: 'Nowhere', pool_length: '25') }
  let(:pages) { [pdf_page(1)] }

  def ok_result(name, rank, timing, **attrs)
    pdf_result(name:, rank:, timing:, year: '1980', team: 'Nuoto Prova', category: 'M45', grounded: true, **attrs)
  end

  def validate(events, pages: self.pages, **attrs)
    document = pdf_document(events:, meeting:, pages:, **attrs)
    [described_class.call(document), document]
  end

  def codes(result)
    result.flags.map(&:code)
  end

  describe 'a clean document' do
    it 'gives an ok report with string keys and no flags' do
      report, = validate([pdf_event('100 m Stile Libero Femmine', [ok_result('ZZONE Ada', '1', '1:10.00', laps: pdf_laps([50, '34.00', '34.00'])),
                                                                   ok_result('ZZTWO Bea', '2', '1:11.00')])])
      expect(report).to eq(
        'pages' => 1, 'events' => 1, 'results' => 2, 'relays' => 0, 'relay_swimmers' => 0, 'rank_scopes' => { 'category' => 1 },
        'coverage' => { 'overall' => 1.0, 'worst_page' => { 'page' => 1, 'ratio' => 1.0 } },
        'flags' => {}, 'errors' => 0, 'warnings' => 0, 'ok' => true, 'flagged' => []
      )
      expect(JSON.parse(JSON.generate(report))).to eq(report)
    end
  end

  describe 'ungrounded' do
    it 'flags a value whose text is not among the words of the record' do
      result = ok_result('ZZONE Ada', '1', '1:10.00')
      result.team = 'Nuoto Fantasma'
      validate([pdf_event('100 m Stile Libero Femmine', [result])])
      expect(result.flags.map { |flag| [flag.code, flag.severity, flag.message] }).to eq(
        [['ungrounded', :error, "team 'Nuoto Fantasma' is not on the page (Fantasma)"]]
      )
    end

    it 'ignores punctuation around the words and skips a record without words' do
      punctuated = ok_result('ZZONE Ada', '1', '1:10.00').tap { |r| r.words << pdf_word('(Nuoto') }
      punctuated.team = 'Nuoto'
      no_words = pdf_result(name: 'ZZTWO Bea', rank: '2', timing: '1:11.00', year: '1980', team: 'Nuoto Prova', category: 'M45')
      validate([pdf_event('100 m Stile Libero Femmine', [punctuated, no_words])])
      expect(codes(punctuated) + codes(no_words)).to be_empty
    end

    it 'grounds a lap value on a number printed inside a word (a packed lap token), never another value' do
      result = ok_result('ZZONE Ada', '1', '1:10.00', laps: pdf_laps([50, '00.35.21', '35,21'])).tap { |r| r.words << pdf_word('-50m00.35.21(35,21)') }
      other = ok_result('ZZTWO Bea', '2', '1:11.00').tap { |r| r.words << pdf_word('-50m00.35.21(35,21)') }
      other.team = '00.35.21'
      validate([pdf_event('100 m Stile Libero Femmine', [result, other])])
      expect(codes(result)).to be_empty
      expect(other.flags.map(&:message)).to eq(["team '00.35.21' is not on the page (00.35.21)"])
    end
  end

  describe 'lap_sum and lap_order' do
    it 'flags deltas that do not match the cumulative times (no tolerance)' do
      result = ok_result('ZZONE Ada', '1', '1:10.00', laps: pdf_laps([50, '34.00', '34.00'], [100, '1:10.01', '36.00']))
      validate([pdf_event('100 m Stile Libero Femmine', [result])])
      expect(codes(result)).to eq(['lap_sum'])
      expect(result.flags.first.message).to include("100m 1'10.01 - 34.00 is not 36.00", "1'10.01 is not the final time 1'10.00")
    end

    it 'flags deltas of a complete list that do not add up to the final time' do
      result = ok_result('ZZONE Ada', '1', '1:10.00', laps: pdf_laps([50, nil, '34.00'], [100, nil, '36.01']))
      validate([pdf_event('100 m Stile Libero Femmine', [result])])
      expect(result.flags.map(&:message)).to eq(["lap times do not add up: deltas add up to 1'10.01, not to the final time 1'10.00"])
    end

    it 'skips the deltas of non-consecutive laps and unreadable values' do
      result = ok_result('ZZONE Ada', '1', '2:20.00', laps: pdf_laps([50, '34.00', '34.00'], [150, '1:45.00', '35.00'], [100, '(1:10,00)', nil]))
      validate([pdf_event('200 m Stile Libero Femmine', [result])])
      expect(codes(result)).to be_empty
    end

    it 'flags cumulative times that do not increase, the final time included' do
      result = ok_result('ZZONE Ada', '1', '1:10.00', laps: pdf_laps([50, '34.00', nil], [75, '33.00', nil], [100, nil, nil]))
      late = ok_result('ZZTWO Bea', '2', '1:11.00', laps: pdf_laps([50, '1:12.00', nil]))
      validate([pdf_event('100 m Stile Libero Femmine', [result, late])])
      expect(result.flags.map { |flag| [flag.code, flag.message] }).to eq([['lap_order', 'cumulative times not increasing at 75m']])
      expect(late.flags.map { |flag| [flag.code, flag.message] }).to eq([['lap_order', 'cumulative times not increasing at 100m']])
    end
  end

  # (0.20.13: a table the profile does not know read with the bands of the page before, FICR "Punteggio Master")
  describe 'duplicate_swim' do
    let(:name) { "#{FFaker::NameIT.last_name.upcase} #{FFaker::NameIT.first_name.upcase}" }

    def codes_of(results) = results.map { |result| codes(result) }

    it 'flags the later of two results with the same time and the same name (case and spacing ignored)' do
      first = ok_result(name, '1', '20:25.60')
      again = ok_result(name.split.map(&:capitalize).join('  '), '1', '20:25.60')
      report, = validate([pdf_event('1500 m Stile Libero Maschi', [first, again])])

      expect(codes_of([first, again])).to eq([[], ['duplicate_swim']])
      expect(report).to include('errors' => 1, 'flags' => { 'duplicate_swim' => 1 })
    end

    it 'flags a name cut short (FICR cuts names), not a short name that only starts the other one' do
      full = name # (long enough for its cut to keep Tokens::CUT_NAME_MIN characters, whatever the random name)
      full = "#{full} #{FFaker::NameIT.first_name.upcase}" while full.size < PdfResults::Tokens::CUT_NAME_MIN + 3
      cut = ok_result(full[0, full.size - 3], '2', '22:00.00')
      short = ok_result('ROSSI', '3', '23:00.00')
      longer = ok_result('ROSSINI MARIO', '4', '23:00.00')
      validate([pdf_event('1500 m Stile Libero Maschi', [ok_result(full, '1', '22:00.00'), cut, short, longer])])

      expect(codes_of([cut, short, longer])).to eq([['duplicate_swim'], [], []])
    end

    it 'leaves out other times, results without a time, and relays' do
      other_time = ok_result(name, '2', '20:25.61')
      no_time = ok_result(name, nil, nil, status: 'DSQ')
      relay_a = pdf_result(relay_name: 'Nuoto Prova A', team: 'Nuoto Prova', rank: '1', timing: '2:00.00')
      relay_b = pdf_result(relay_name: 'Nuoto Prova A', team: 'Nuoto Prova', rank: '1', timing: '2:00.00')
      validate([pdf_event('1500 m Stile Libero Maschi', [ok_result(name, '1', '20:25.60'), other_time, no_time]),
                pdf_event('4x50 m Stile Libero Mistaffetta', [relay_a, relay_b])])

      expect([other_time, no_time, relay_a, relay_b].flat_map { |result| codes(result) }).not_to include('duplicate_swim')
    end
  end

  describe 'rank_order' do
    it 'flags a worse rank with a faster time, within the same category only, ties allowed' do
      first = ok_result('ZZONE Ada', '1', '1:10.00')
      tie = ok_result('ZZTWO Bea', '2', '1:10.00')
      faster = ok_result('ZZTRE Cleo', '3', '1:09.00')
      other_category = ok_result('ZZQUA Dea', '1', '1:30.00', category: 'M50')
      validate([pdf_event('100 m Stile Libero Femmine', [first, tie, faster, other_category])])
      expect([first, tie, other_category].flat_map { |result| codes(result) }).to be_empty
      expect(faster.flags.map(&:message)).to eq(["rank 3 (1'09.00) is faster than rank 1 (1'10.00)"])
    end

    it 'checks each heat on its own when the ranks restart per heat, and skips results with a status' do
      results = [ok_result('ZZONE Ada', '1', '1:20.00', heat: '1'), ok_result('ZZTWO Bea', '2', '1:21.00', heat: '1'),
                 ok_result('ZZTRE Cleo', '1', '1:10.00', heat: '2'), ok_result('ZZQUA Dea', '2', '1:11.00', heat: '2'),
                 ok_result('ZZCIN Eva', '3', '0:50.00', status: 'Squal.', heat: '2')]
      validate([pdf_event('100 m Stile Libero Femmine', results)])
      expect(results.flat_map { |result| codes(result) }).to be_empty
    end

    it 'checks the whole event when the ranks run across the categories (a summary listing), and still finds a misread time' do
      results = [ok_result('ZZONE Ada', '1', '1:10.00'), ok_result('ZZTWO Bea', '2', '1:11.00', category: 'M50'),
                 ok_result('ZZTRE Cleo', '3', '1:12.00'), ok_result('ZZQUA Dea', '4', '1:09.50', category: 'M50'),
                 ok_result('ZZCIN Eva', '5', '1:14.00', category: 'M55')]
      report, = validate([pdf_event('100 m Stile Libero Femmine', results)])
      expect(report['rank_scopes']).to eq('event' => 1)
      expect(results.first(3).flat_map { |result| codes(result) }).to be_empty
      expect(results.fourth.flags.map(&:message)).to eq(["rank 4 (1'09.50) is faster than rank 3 (1'12.00)"])
    end
  end

  describe PdfResults::Validation::RankScope do
    def scope_of(results, title = '100 m Stile Libero Femmine')
      described_class.call(pdf_event(title, results))
    end

    def ranked(name, rank, timing, **attrs)
      pdf_result(name:, rank:, timing:, year: '1980', team: 'Nuoto Prova', category: 'M45', **attrs)
    end

    it 'is :category for ranks restarting in each category + gender (ties share a rank)' do
      results = [ranked('ZZA Ada', '1', '1:10.00'), ranked('ZZB Bea', '1', '1:10.00'), ranked('ZZC Cleo', '3', '1:12.00'),
                 ranked('ZZD Dea', '1', '1:20.00', category: 'M55')]
      expect(scope_of(results)).to eq(:category)
    end

    it 'is :heat for positions in each heat, :event for positions across the categories' do
      heats = [ranked('ZZA Ada', '1', '1:20.00', heat: '1'), ranked('ZZB Bea', '2', '1:21.00', heat: '1', category: 'M55'),
               ranked('ZZC Cleo', '1', '1:10.00', heat: '2', category: 'M55'), ranked('ZZD Dea', '2', '1:11.00', heat: '2')]
      summary = [ranked('ZZA Ada', '1', '1:10.00'), ranked('ZZB Bea', '2', '1:11.00', category: 'M55'), ranked('ZZC Cleo', '3', '1:12.00')]
      expect(scope_of(heats)).to eq(:heat)
      expect(scope_of(summary)).to eq(:event)
    end

    it 'never keeps category ranks it cannot verify: an unknown category or gender' do
      no_category = [ranked('ZZA Ada', '1', '1:10.00', category: nil), ranked('ZZB Bea', '2', '1:11.00', category: nil)]
      no_gender = [ranked('ZZA Ugo', '1', '1:10.00'), ranked('ZZB Eva', '1', '1:15.00')]
      expect(scope_of(no_category)).to eq(:event)
      expect(scope_of(no_gender, '100 m Stile Libero')).to eq(:event)
    end

    it 'is :category for a single result, for an event without ranked results, and :event when no scope agrees' do
      expect(scope_of([ranked('ZZA Ada', '1', '1:10.00')])).to eq(:category)
      expect(scope_of([ranked('ZZA Ada', nil, nil, status: 'Squal.')])).to eq(:category)
      expect(scope_of([ranked('ZZA Ada', '2', '1:10.00')])).to eq(:event)
    end
  end

  describe 'year' do
    it 'flags unreadable and implausible years of birth (FIN reference year, youngest category 16)' do
      young = ok_result('ZZONE Ada', '1', '1:10.00', year: '2010')
      old = ok_result('ZZTWO Bea', '2', '1:11.00', year: '1915')
      junk = ok_result('ZZTRE Cleo', '3', '1:12.00', year: 'abc')
      fine = ok_result('ZZQUA Dea', '4', '1:13.00', year: '2009')
      validate([pdf_event('100 m Stile Libero Femmine', [young, old, junk, fine])])
      expect(young.flags.map(&:message)).to eq(['year 2010 is implausible for a Master swimmer (1920..2009)'])
      expect(old.flags.map(&:message)).to eq(['year 1915 is implausible for a Master swimmer (1920..2009)'])
      expect(junk.flags.map(&:message)).to eq(["year 'abc' is not a year of birth"])
      expect(codes(fine)).to be_empty
    end

    # Review of 0.20.29: relay years pair with the swimmers in print order (GoAndSwim), so a missing one may shift the rest.
    it 'warns when some relay members print a year and others none: the years may be shifted', :aggregate_failures do
      members = [pdf_member('ZZREL Uno', '1980'), pdf_member('ZZREL Due', '1981'), pdf_member('ZZREL Tre', '1982'), pdf_member('ZZREL Quattro', nil)]
      partial = pdf_result(relay_name: 'Nuoto Prova A', team: 'Nuoto Prova', rank: '1', timing: '2:00.00', category: '160-199', swimmers: members,
                           grounded: true)
      bare = pdf_result(relay_name: 'Nuoto Prova B', team: 'Nuoto Prova', rank: '2', timing: '2:01.00', category: '160-199',
                        swimmers: Array.new(4) { |idx| pdf_member("ZZREL Bare#{idx}", nil) }, grounded: true)
      validate([pdf_event('4x50 m Stile Libero Femmine', [partial, bare])])
      expect(partial.flags.map { |flag| [flag.code, flag.severity, flag.message] })
        .to eq([['year', :warn, "member 4 has no year, 3 of 4 do (where the years are read in print order, the missing one may be another member's)"]])
      expect(codes(bare)).to be_empty
    end

    # (0.20.45) one warning per relay, naming no member as the one missing for sure
    it 'warns once for a relay with two members without a year' do
      members = [pdf_member('ZZREL Uno', '1980'), pdf_member('ZZREL Due', '1981'), pdf_member('ZZREL Tre', nil), pdf_member('ZZREL Quattro', '')]
      relay = pdf_result(relay_name: 'Nuoto Prova C', team: 'Nuoto Prova', rank: '1', timing: '2:00.00', category: '160-199', swimmers: members,
                         grounded: true)
      validate([pdf_event('4x50 m Stile Libero Femmine', [relay])])
      expect(relay.flags.map(&:message))
        .to eq(["members 3, 4 have no year, 2 of 4 do (where the years are read in print order, the missing ones may be other members')"])
    end

    it 'takes the given meeting date when the document prints none' do
      meeting.date = nil
      result = ok_result('ZZONE Ada', '1', '1:10.00', year: '2010')
      described_class.call(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', [result])], meeting:, pages:), meeting_date: '2026-10-24')
      expect(codes(result)).to be_empty # (reference 2027: 17 years old)
    end

    it 'uses the next year as reference for a meeting from September on' do
      meeting.date = '2025-10-12'
      result = ok_result('ZZONE Ada', '1', '1:10.00', year: '2010')
      validate([pdf_event('100 m Stile Libero Femmine', [result])])
      expect(codes(result)).to be_empty
    end
  end

  describe 'no_timing' do
    it 'flags a result with neither a timing nor a status' do
      missing = ok_result('ZZONE Ada', '1', nil)
      dsq = ok_result('ZZTWO Bea', nil, nil, status: 'Squal.')
      validate([pdf_event('100 m Stile Libero Femmine', [missing, dsq])])
      expect(missing.flags.map { |flag| [flag.code, flag.severity] }).to eq([['no_timing', :error]])
      expect(codes(dsq)).to be_empty
    end
  end

  describe 'relay_swimmers' do
    def relay(count)
      members = Array.new(count) { |idx| pdf_member("ZZREL Swimmer#{idx}", '1980') }
      pdf_result(relay_name: 'Nuoto Prova A', team: 'Nuoto Prova', rank: '1', timing: '2:00.00', category: '160-199', swimmers: members, grounded: true)
    end

    it 'flags a relay with a number of members other than its phases' do
      three = relay(3)
      none = relay(0)
      four = relay(4)
      six = relay(5)
      report, = validate([pdf_event('4x50 m Stile Libero Femmine', [three, none, four]), pdf_event('6x50 Stile Libero Femmine', [six])])
      expect(three.flags.map { |flag| [flag.code, flag.severity, flag.message] }).to eq([['relay_swimmers', :error, '3 relay member(s) instead of 4']])
      expect(none.flags.map { |flag| [flag.code, flag.severity] }).to eq([['relay_swimmers', :warn]])
      expect(codes(four)).to be_empty
      expect(six.flags.map(&:message)).to eq(['5 relay member(s) instead of 6'])
      expect(report).to include('relays' => 4, 'relay_swimmers' => 12)
    end

    # (0.20.50) with the members printed on one line (DBMEETING, relay.swimmer_rows.separator) a relay reading none has
    # its member text read elsewhere (in the team): an error; the other profiles print no member for some relays
    it 'flags a relay without members as an error with a separator profile only', :aggregate_failures do
      dbmeeting = relay(0)
      validate([pdf_event('4x50 m Stile Libero Femmine', [dbmeeting])], profile_id: 'dbmeeting')
      expect(dbmeeting.flags.map { |flag| [flag.code, flag.severity] }).to eq([['relay_swimmers', :error]])
      fin = relay(0)
      validate([pdf_event('4x50 m Stile Libero Femmine', [fin])], profile_id: 'fin')
      expect(fin.flags.map { |flag| [flag.code, flag.severity] }).to eq([['relay_swimmers', :warn]])
    end

    # (0.20.52) a profile trial validates with its candidate profile, whatever id it carries
    it 'takes the separator mode of the profile it is given over the profile id of the document', :aggregate_failures do
      not_inline = relay(0)
      document = pdf_document(events: [pdf_event('4x50 m Stile Libero Femmine', [not_inline])], meeting:, pages:, profile_id: 'dbmeeting')
      described_class.call(document, profile: PdfResults::ProfileRegistry.find('fin'))
      expect(not_inline.flags.map { |flag| [flag.code, flag.severity] }).to eq([['relay_swimmers', :warn]])
      inline = relay(0)
      document = pdf_document(events: [pdf_event('4x50 m Stile Libero Femmine', [inline])], meeting:, pages:, profile_id: 'dbmeeting_draft')
      described_class.call(document, profile: PdfResults::ProfileRegistry.find('dbmeeting'))
      expect(inline.flags.map { |flag| [flag.code, flag.severity] }).to eq([['relay_swimmers', :error]])
    end
  end

  describe 'page checks' do
    it 'flags anchors vs records, low coverage and missing profiles on the document' do
      pages = [pdf_page(1, anchors: 10, records: 9), pdf_page(2, words: 100, assigned: 95), pdf_page(3, words: 100, assigned: 85),
               pdf_page(4, profile_id: nil)]
      report, document = validate([], pages:)
      expect(document.flags.map { |flag| [flag.code, flag.page, flag.severity] }).to eq(
        [['anchors_vs_records', 1, :error], ['coverage', 2, :warn], ['coverage', 3, :error], ['no_profile', 4, :warn]]
      )
      expect(report['coverage']).to eq('overall' => 0.95, 'worst_page' => { 'page' => 3, 'ratio' => 0.85 })
    end

    it 'is an error when no page has a profile' do
      _report, document = validate([], pages: [pdf_page(1, profile_id: nil)], profile_id: nil)
      expect(document.flags.map { |flag| [flag.code, flag.page, flag.severity] }).to eq([['no_profile', 1, :warn], ['no_profile', nil, :error]])
    end

    it "keeps the reader's own no_profile flag of a page instead of adding one" do
      reader_flag = PdfResults::Records::Flag.new(code: :no_profile, message: 'no layout profile matches this page', page: 2, severity: :error)
      _report, document = validate([], pages: [pdf_page(1), pdf_page(2, profile_id: nil)], flags: [reader_flag])
      expect(document.flags).to eq([reader_flag])
    end
  end

  describe 'report' do
    let(:reader_flag) { PdfResults::Records::Flag.new(code: :reader_guess, message: 'column guessed', page: 1, severity: :warn) }
    let(:results) do
      [ok_result('ZZONE Ada', '1', nil, flags: [reader_flag]), ok_result('ZZTWO Bea', '2', '1:11.00', year: '2015')]
    end
    let(:pages) { [pdf_page(1, anchors: 3, records: 2)] }

    it 'counts every flag (the reader ones too), lists the errors first and stays the same when run again' do
      report, document = validate([pdf_event('100 m Stile Libero Femmine', results)])
      expect(report).to include('flags' => { 'anchors_vs_records' => 1, 'no_timing' => 1, 'reader_guess' => 1, 'year' => 1 },
                                'errors' => 2, 'warnings' => 2, 'ok' => false)
      expect(report['flagged'].pluck('code')).to eq(%w[anchors_vs_records no_timing reader_guess year])
      expect(report['flagged'].second).to eq('page' => 1, 'event' => '100SL F', 'name' => 'ZZONE Ada', 'code' => 'no_timing',
                                             'severity' => 'error', 'message' => "neither a timing nor a status (timing '')")
      expect(described_class.call(document)).to eq(report)
    end

    it 'lists at most 50 flagged rows' do
      many = Array.new(60) { |idx| ok_result("ZZMANY N#{idx}", (idx + 1).to_s, nil) }
      report, = validate([pdf_event('100 m Stile Libero Femmine', many)], pages: [pdf_page(1)])
      expect(report['errors']).to eq(60)
      expect(report['flagged'].size).to eq(50)
    end
  end
end
