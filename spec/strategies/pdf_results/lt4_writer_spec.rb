# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PdfResults::Lt4Writer, type: :strategy do
  include PdfRecordsHelpers

  let(:season) { GogglesDb::Season.find(242) }
  let(:categories) { PdfResults::CategoriesCache.cached_for(season) }
  let(:meeting) { PdfResults::Records::Meeting.new(name: 'Trofeo di Prova', date: '15 marzo 2025', place: 'Nowhere', pool_length: '25') }

  def write(document, link: {}, pdf_sha256: nil, fallback_date: nil)
    described_class.call(document, season_id: season.id, link:, pdf_sha256:, categories:, fallback_date:)
  end

  def individual(name, year, team: 'Nuoto Prova', **attrs)
    pdf_result(name:, year:, team:, **attrs)
  end

  def first_results(lt4)
    lt4['events'].first['results']
  end

  describe '.outdated?' do
    it 'is true only for an output of this writer older than WRITER_VERSION' do
      current = described_class::WRITER_VERSION
      expect(described_class.outdated?('source' => 'pdf_profile')).to be(true)
      expect(described_class.outdated?('source' => 'pdf_profile', 'writer_version' => current - 1)).to be(true)
      expect(described_class.outdated?('source' => 'pdf_profile', 'writer_version' => current)).to be(false)
      expect(described_class.outdated?('source' => 'crawler')).to be(false)
      expect(described_class.outdated?(nil)).to be(false)
      expect(described_class.outdated?('pdf_profile')).to be(false)
    end
  end

  describe 'root' do
    subject(:lt4) { write(root_document, pdf_sha256: 'abc123') }

    def root_document
      result = individual('ZZPROVA Anna', '1980', rank: '1', timing: '1:10.50', category: 'M45')
      flag = PdfResults::Records::Flag.new(code: 'reader_note', message: 'odd header', page: 2, severity: :warn)
      pdf_document(events: [pdf_event('100 m Stile Libero Femmine', [result])], meeting:, flags: [flag])
    end

    it 'has the LT4 keys in the crawler order, with the printed header' do
      expect(lt4.keys).to eq(%w[layoutType meetingName dates place poolLength seasonId swimmers teams events teamRankings _meta])
      expect(lt4).to include('layoutType' => 4, 'meetingName' => 'Trofeo di Prova', 'dates' => '2025-03-15', 'place' => 'Nowhere',
                             'poolLength' => '25', 'seasonId' => 242, 'teamRankings' => [])
    end

    it 'describes its origin in _meta (never meeting_only) and turns the flags into readable warnings' do
      meta = lt4['_meta']
      expect(meta).to include('source' => 'pdf_profile', 'profile' => 'test_profile', 'profile_version' => 1, 'pdf_sha256' => 'abc123')
      expect(meta).not_to have_key('meeting_only')
      expect { Time.iso8601(meta['generated_at']) }.not_to raise_error
      expect(meta['warnings']).to eq(['p. 2: odd header'])
    end

    it 'is JSON-safe and deterministic (but for generated_at)' do
      expect(JSON.parse(JSON.generate(lt4))).to eq(lt4)
      again = write(root_document, pdf_sha256: 'abc123')
      expect(again.merge('_meta' => again['_meta'].except('generated_at'))).to eq(lt4.merge('_meta' => lt4['_meta'].except('generated_at')))
    end
  end

  describe 'header' do
    let(:document) { pdf_document(events: [], meeting:) }

    it 'takes the link values first (string or symbol keys) and the printed ones for the rest' do
      lt4 = write(document, link: { meetingName: 'Official name', 'meetingURL' => 'https://fin.example/m/1', 'resultsPdfURL' => 'https://fin.example/r.pdf',
                                    'dates' => '2025-03-15,2025-03-16', 'venueName' => 'Piscina X', 'poolLength' => '50' })
      expect(lt4).to include('meetingName' => 'Official name', 'meetingURL' => 'https://fin.example/m/1', 'resultsPdfURL' => 'https://fin.example/r.pdf',
                             'dates' => '2025-03-15,2025-03-16', 'place' => 'Nowhere', 'venueName' => 'Piscina X', 'poolLength' => '50')
    end

    it 'ignores link dates that are not ISO and keeps an ISO printed date as it is' do
      lt4 = write(pdf_document(events: [], meeting: meeting.dup.tap { |m| m.date = '2025-04-01' }), link: { 'dates' => '1 aprile' })
      expect(lt4['dates']).to eq('2025-04-01')
    end

    it 'leaves out the keys without a value' do
      lt4 = write(pdf_document(events: [], meeting: PdfResults::Records::Meeting.new))
      expect(lt4.keys).to eq(%w[layoutType seasonId swimmers teams events teamRankings _meta])
    end

    it 'takes the fallback date (the PDF file name) only when neither the link nor the PDF gives a date' do
      undated = pdf_document(events: [], meeting: PdfResults::Records::Meeting.new(name: 'Trofeo di Prova'))
      expect(write(undated, fallback_date: '2025-05-04')['dates']).to eq('2025-05-04')
      expect(write(undated, fallback_date: 'not a date')).not_to have_key('dates')
      expect(write(pdf_document(events: [], meeting:), fallback_date: '2025-05-04')['dates']).to eq('2025-03-15')
      expect(write(undated, link: { 'dates' => '2025-06-01' }, fallback_date: '2025-05-04')['dates']).to eq('2025-06-01')
    end
  end

  describe 'individual results' do
    let(:results) do
      [
        individual('ZZPROVA Anna', '1980', rank: '1', timing: '1:10.50', category: 'M45', score: '812,45', lane: '4', heat: '2', heat_rank: '1',
                                           nation: 'ITA', badge_code: 'ABC123',
                                           laps: pdf_laps([50, '33.20', '33.20'], [100, '1:10.50', '37.30'])),
        individual('ZZTEST Bianca Maria', '82', team: 'Swim Test', rank: '1', timing: "1'12.00", category: 'M 40',
                                                laps: pdf_laps([25, nil, '16.00'], [50, '34.00', nil], [75, nil, nil])),
        individual('ZZD`ANGELO Carla', '1979', status: 'Squal.', dsq_reason: 'Partenza anticipata', category: 'M45'),
        individual('ZZASSENTE Dina', '1979', status: 'Ass.', category: 'M45'),
        individual('ZZFUORI Elsa', '1979', status: 'f.g.', timing: "1'20.00", category: 'M45')
      ]
    end
    let(:lt4) { write(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', results)], meeting:)) }
    let(:rows) { first_results(lt4) }

    it 'groups them in an event with the crawler keys' do
      expect(lt4['events'].size).to eq(1)
      expect(lt4['events'].first.except('results')).to eq(
        'eventCode' => '100SL', 'eventGender' => 'F', 'eventLength' => '100', 'eventStroke' => 'SL',
        'eventDescription' => '100m Stile Libero', 'relay' => false
      )
    end

    it 'writes a complete row in the crawler shape and formats' do
      expect(rows.first).to eq(
        'ranking' => 1, 'swimmer' => 'F|ZZPROVA|Anna|1980|Nuoto Prova', 'gender' => 'F', 'team' => 'Nuoto Prova',
        'timing' => "1'10.50", 'category' => 'M45', 'heat' => 2, 'heat_position' => 1, 'lane' => 4, 'nation' => 'ITA',
        'disqualified' => false, 'standard_points' => 812.45, 'source_badge' => 'ABC123',
        'laps' => [{ 'distance' => '50m', 'timing' => '33.20', 'delta' => '33.20' }]
      )
    end

    it 'derives missing cumulative and delta values and drops a lap without a cumulative' do
      expect(rows.second['laps']).to eq(
        [{ 'distance' => '25m', 'timing' => '16.00', 'delta' => '16.00' }, { 'distance' => '50m', 'timing' => '34.00', 'delta' => '18.00' }]
      )
      expect(lt4['_meta']['warnings']).to include(a_string_matching(/ZZTEST Bianca Maria: lap 75m left out/))
    end

    it 'normalises the category, the year and the name' do
      expect(rows.second).to include('category' => 'M40', 'swimmer' => 'F|ZZTEST|Bianca Maria|1982|Swim Test')
      expect(rows.third['swimmer']).to eq("F|ZZD'ANGELO|Carla|1979|Nuoto Prova")
    end

    it 'flags a DSQ with its label, keeps a DNS without timing and marks an out-of-race swim' do
      expect(rows.third).to include('disqualified' => true, 'disqualification_notes' => 'Partenza anticipata')
      expect(rows.third).not_to include('ranking', 'timing')
      expect(rows.fourth).to include('disqualified' => false)
      expect(rows.fourth).not_to include('timing', 'disqualification_notes', 'out_of_race')
      expect(rows.fifth).to include('out_of_race' => true, 'timing' => "1'20.00", 'disqualified' => false)
    end

    it "writes the printed outcome marker as 'status' (Data-Fix keeps a no-show's marker as its note)", :aggregate_failures do
      expect(rows.third).to include('status' => 'Squal.')
      expect(rows.fourth).to include('status' => 'Ass.')
      expect(rows.first).not_to include('status')
      # (the reader gives the canonical status and the token as printed; a section's status prints no token)
      read = individual('ZZNP Ugo', '1980', status: 'DNS', status_text: 'NP', category: 'M45')
      section = individual('ZZNC Ugo', '1981', status: 'NC', category: 'M45')
      written = first_results(write(pdf_document(events: [pdf_event('100 m Stile Libero Maschi', [read, section])], meeting:)))
      expect(written.map { |row| row.slice('disqualified', 'status') }).to eq(
        [{ 'disqualified' => false, 'status' => 'NP' }, { 'disqualified' => false, 'status' => 'NC' }]
      )
    end

    it 'does not mark a not-classified row without a time as out of race' do
      absent = individual('ZZABSENT Ugo', '1980', status: 'NC', category: 'M45')
      row = first_results(write(pdf_document(events: [pdf_event('100 m Stile Libero Maschi', [absent])], meeting:))).first
      expect(row).to include('disqualified' => false)
      expect(row).not_to include('out_of_race', 'timing')
    end

    it "marks out of race a ranked row the reader flagged with an 'FC' marker" do
      marked = individual('ZZFC Gina', '1980', rank: '1', timing: '1:15.00', category: 'M45')
      marked.flags << PdfResults::Records::Flag.new(code: :out_of_race, message: 'out of race: FC', page: 1, severity: :warn)
      row = first_results(write(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', [marked])], meeting:))).first
      expect(row).to include('out_of_race' => true, 'ranking' => 1, 'disqualified' => false)
    end

    it 'reads the heat number of a split heat ("5 SX") and of a single heat ("unica")' do
      split = individual('ZZHEAT One', '1980', rank: '1', timing: '1:10.00', category: 'M45', heat: '5 SX')
      single = individual('ZZHEAT Two', '1980', rank: '1', timing: '1:11.00', category: 'M40', heat: 'unica')
      odd = individual('ZZHEAT Tre', '1980', rank: '1', timing: '1:12.00', category: 'M50', heat: '1234')
      heats = first_results(write(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', [split, single, odd])], meeting:))).pluck('heat')
      expect(heats).to eq([5, 1, nil])
    end

    it 'fills the swimmers and teams dictionaries, sorted by key' do
      expect(lt4['swimmers'].keys).to eq(lt4['swimmers'].keys.sort)
      expect(lt4['swimmers']['F|ZZPROVA|Anna|1980|Nuoto Prova']).to eq(
        'lastName' => 'ZZPROVA', 'firstName' => 'Anna', 'gender' => 'F', 'year' => 1980, 'team' => 'Nuoto Prova', 'category' => 'M45'
      )
      expect(lt4['teams']).to eq('Nuoto Prova' => { 'name' => 'Nuoto Prova' }, 'Swim Test' => { 'name' => 'Swim Test' })
    end
  end

  describe 'printed ranks that are not category ranks' do
    def rows_and_event(results)
      event = write(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', results)], meeting:))['events'].first
      [event['results'], event]
    end

    it 'keeps the ranks of a listing by category (no marker)' do
      rows, event = rows_and_event([individual('ZZA Ada', '1980', rank: '1', timing: '1:10.00', category: 'M45'),
                                    individual('ZZB Bea', '1980', rank: '2', timing: '1:12.00', category: 'M45'),
                                    individual('ZZC Cleo', '1970', rank: '1', timing: '1:20.00', category: 'M55')])
      expect(event).not_to have_key('ranks')
      expect(rows.pluck('ranking')).to eq([1, 2, 1])
    end

    it 'gives a tied row with no printed rank the ranking of the row before it (same category, gender and time)' do
      rows, event = rows_and_event([individual('ZZA Ada', '1980', rank: '1', timing: '1:10.00', category: 'M45'),
                                    individual('ZZB Bea', '1980', timing: '1:10.00', category: 'M45'),
                                    individual('ZZC Cleo', '1980', rank: '3', timing: '1:11.00', category: 'M45'),
                                    individual('ZZD Dea', '1980', timing: '1:12.00', category: 'M45'),
                                    individual('ZZE Eva', '1970', timing: '1:12.00', category: 'M55')])
      expect(event).not_to have_key('ranks')
      expect(rows.pluck('ranking')).to eq([1, 1, 3, nil, nil])
    end

    it "marks a heat sheet without a summary 'heat': no ranking, the printed position kept as heat position" do
      rows, event = rows_and_event([individual('ZZA Ada', '1980', rank: '1', timing: '1:20.00', category: 'M45', heat: '1'),
                                    individual('ZZB Bea', '1970', rank: '2', timing: '1:25.00', category: 'M55', heat: '1'),
                                    individual('ZZC Cleo', '1980', rank: '1', timing: '1:10.00', category: 'M45', heat: '2'),
                                    individual('ZZD Dea', '1970', rank: '2', timing: '1:12.00', category: 'M55', heat: '2')])
      expect(event['ranks']).to eq('heat')
      expect(rows.map { |row| row.slice('ranking', 'heat', 'heat_position') }).to eq(
        [{ 'heat' => 1, 'heat_position' => 1 }, { 'heat' => 1, 'heat_position' => 2 }, { 'heat' => 2, 'heat_position' => 1 }, { 'heat' => 2, 'heat_position' => 2 }]
      )
    end

    it "marks a summary across categories 'event': no ranking, the heat position from the summary kept" do
      rows, event = rows_and_event([individual('ZZA Ada', '1980', rank: '1', timing: '1:10.00', category: 'M45', heat: '2', heat_rank: '1'),
                                    individual('ZZB Bea', '1970', rank: '2', timing: '1:11.00', category: 'M55', heat: '2', heat_rank: '2'),
                                    individual('ZZC Cleo', '1980', rank: '3', timing: '1:12.00', category: 'M45', heat: '1', heat_rank: '1')])
      expect(event['ranks']).to eq('event')
      expect(rows.map { |row| row.slice('ranking', 'heat_position') }).to eq([{ 'heat_position' => 1 }, { 'heat_position' => 2 }, { 'heat_position' => 1 }])
    end
  end

  describe 'gender' do
    it 'never guesses one: an unknown gender gives an empty key prefix and an empty event gender' do
      lt4 = write(pdf_document(events: [pdf_event('100 Rana', [individual('ZZNOGENDER Pat', '1980', rank: '1', timing: '1:30.00', category: 'M45')])], meeting:))
      event = lt4['events'].first
      expect(event['eventGender']).to eq('')
      expect(event['results'].first['swimmer']).to eq('|ZZNOGENDER|Pat|1980|Nuoto Prova')
      expect(event['results'].first).not_to have_key('gender')
      expect(lt4['swimmers']['|ZZNOGENDER|Pat|1980|Nuoto Prova']).not_to have_key('gender')
    end

    it 'splits a gender-less title by the genders printed on the rows' do
      lt4 = write(pdf_document(events: [pdf_event('100 Rana', [individual('ZZONE Ugo', '1980', gender: 'M', rank: '1', timing: '1:20.00', category: 'M45'),
                                                               individual('ZZTWO Eva', '1980', gender: 'F', rank: '1', timing: '1:30.00', category: 'M45')])],
                               meeting:))
      expect(lt4['events'].map { |event| [event['eventCode'], event['eventGender'], event['results'].size] }).to eq([['100RA', 'M', 1], ['100RA', 'F', 1]])
    end

    it 'lends the gender printed for the same swimmer elsewhere in the document' do
      lt4 = write(pdf_document(events: [pdf_event('100 Rana', [individual('ZZSAME Ivo', '1980', rank: '1', timing: '1:20.00', category: 'M45')]),
                                        pdf_event('50 Rana Maschi', [individual('ZZSAME Ivo', '1980', rank: '1', timing: '40.00', category: 'M45')])],
                               meeting:))
      expect(lt4['events'].pluck('eventGender')).to eq(%w[M M])
      expect(lt4['swimmers'].keys).to eq(['M|ZZSAME|Ivo|1980|Nuoto Prova'])
    end
  end

  describe 'categories' do
    it 'computes a category that is missing or not a season code from the year of birth' do
      lt4 = write(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', [individual('ZZCAT One', '1980', rank: '1', timing: '1:10.00'),
                                                                                 individual('ZZCAT Two', '1980', rank: '2', timing: '1:11.00', category: 'Z99')])],
                               meeting:))
      expect(first_results(lt4).pluck('category')).to eq(%w[M45 M45])
    end

    it 'leaves an unresolvable category out, with a warning' do
      lt4 = write(pdf_document(events: [pdf_event('100 m Stile Libero Femmine', [individual('ZZCAT Three', nil, rank: '1', timing: '1:10.00')])], meeting:))
      expect(first_results(lt4).first).not_to have_key('category')
      expect(lt4['_meta']['warnings']).to include(a_string_matching(/ZZCAT Three: category unresolved/))
    end
  end

  describe 'relay results' do
    let(:members) do
      [pdf_member('ZZPROVA Anna', '1980'), pdf_member('ZZRELAY Dora', '1975'), pdf_member('ZZRELAY Elena', '1970'), pdf_member('ZZRELAY Fulvia', '1979')]
    end
    let(:relay) do
      pdf_result(rank: '1', relay_name: 'Nuoto Prova A', team: 'Nuoto Prova', category: 'M120', timing: '2:20.00', lane: '3', score: '900,10',
                 swimmers: members, laps: pdf_laps([50, '35.00', nil], [100, '1:10.00', nil]))
    end
    let(:lt4) { write(pdf_document(events: [pdf_event('4x50 m Stile Libero Femmine', [relay])], meeting:)) }
    let(:row) { first_results(lt4).first }

    context 'with the leg times printed with the members, as DBMEETING prints them (0.20.47 final review)' do
      let(:relay) do
        pdf_result(rank: '4', relay_name: 'Nuoto Prova A', team: 'Nuoto Prova', category: 'M120', timing: '2:05.03', swimmers: members,
                   laps: pdf_laps([50, nil, '00 29 24'], [100, nil, '00 32 88'], [150, nil, '00 32 81']))
      end

      it 'writes each leg time and the cumulative times derived from them' do
        expect(row['laps'].map { |lap| lap.slice('distance', 'timing', 'delta') }).to eq(
          [{ 'distance' => '50m', 'timing' => '29.24', 'delta' => '29.24' }, { 'distance' => '100m', 'timing' => "1'02.12", 'delta' => '32.88' },
           { 'distance' => '150m', 'timing' => "1'34.93", 'delta' => '32.81' }, { 'distance' => '200m', 'timing' => "2'05.03", 'delta' => '30.10' }]
        )
      end
    end

    it 'writes the relay event and row in the crawler shape' do
      expect(lt4['events'].first.except('results')).to eq(
        'eventCode' => '4X50SL', 'eventGender' => 'F', 'eventLength' => '4X50', 'eventStroke' => 'SL',
        'eventDescription' => '4X50m Stile Libero', 'relay' => true
      )
      expect(row.except('laps')).to eq(
        'relay' => true, 'ranking' => 1, 'team' => 'Nuoto Prova', 'timing' => "2'20.00", 'category' => '120-159', 'lane' => 3,
        'disqualified' => false, 'standard_points' => 900.1, 'relay_name' => 'Nuoto Prova A', 'gender' => 'F'
      )
    end

    it 'writes one lap per leg with its swimmer, even without a split time' do
      expect(row['laps']).to eq(
        [
          { 'distance' => '50m', 'timing' => '35.00', 'delta' => '35.00', 'swimmer' => 'F|ZZPROVA|Anna|1980|Nuoto Prova' },
          { 'distance' => '100m', 'timing' => "1'10.00", 'delta' => '35.00', 'swimmer' => 'F|ZZRELAY|Dora|1975|Nuoto Prova' },
          { 'distance' => '150m', 'delta' => '', 'swimmer' => 'F|ZZRELAY|Elena|1970|Nuoto Prova' },
          { 'distance' => '200m', 'timing' => "2'20.00", 'delta' => '', 'swimmer' => 'F|ZZRELAY|Fulvia|1979|Nuoto Prova' }
        ]
      )
    end

    it 'puts the relay-only swimmers in the swimmers dictionary' do
      expect(lt4['swimmers'].keys).to contain_exactly(
        'F|ZZPROVA|Anna|1980|Nuoto Prova', 'F|ZZRELAY|Dora|1975|Nuoto Prova', 'F|ZZRELAY|Elena|1970|Nuoto Prova', 'F|ZZRELAY|Fulvia|1979|Nuoto Prova'
      )
      expect(lt4['swimmers']['F|ZZRELAY|Dora|1975|Nuoto Prova']).to include('team' => 'Nuoto Prova', 'year' => 1975, 'category' => 'M50')
    end

    it 'computes the category from the age sum and the gender from the members of a mixed relay' do
      mixed = [pdf_member('ZZMIX Ugo', '1980', gender: 'M'), pdf_member('ZZMIX Eva', '1980', gender: 'F'),
               pdf_member('ZZMIX Ivo', '1980', gender: 'M'), pdf_member('ZZMIX Ada', '1980', gender: 'F')]
      lt4 = write(pdf_document(events: [pdf_event('Staffetta 4x50 Stile Libero', [pdf_result(rank: '1', team: 'Nuoto Prova', timing: '2:10.00', swimmers: mixed)])],
                               meeting:))
      expect(lt4['events'].first['eventGender']).to eq('X')
      expect(first_results(lt4).first).to include('gender' => 'X', 'category' => '160-199', 'relay_name' => 'Nuoto Prova')
    end

    it 'warns about a relay whose gender stays unknown' do
      lt4 = write(pdf_document(events: [pdf_event('4x50 Stile Libero', [pdf_result(rank: '1', team: 'Nuoto Prova', timing: '2:10.00', swimmers: members)])],
                               meeting:))
      expect(lt4['events'].first['eventGender']).to eq('')
      expect(first_results(lt4).first).not_to have_key('gender')
      expect(lt4['_meta']['warnings']).to include(a_string_matching(/relay gender unknown/))
    end

    it 'turns the leg ends of a 4x100 into leg times and leaves the sub-laps out, with a warning' do
      laps = pdf_laps([50, '30.00', '30.00'], [100, '1:05.00', '35.00'], [150, '1:36.00', '31.00'], [200, '2:12.00', '36.00'])
      lt4 = write(pdf_document(events: [pdf_event('4x100 Misti Maschi', [pdf_result(rank: '1', team: 'Nuoto Prova', timing: '4:30.00', category: '160-199',
                                                                                    swimmers: members.map { |m| m.dup.tap { |x| x.gender = 'M' } }, laps:)])],
                               meeting:))
      expect(first_results(lt4).first['laps'].map { |lap| lap.except('swimmer') }).to eq(
        [{ 'distance' => '100m', 'timing' => "1'05.00", 'delta' => "1'05.00" }, { 'distance' => '200m', 'timing' => "2'12.00", 'delta' => "1'07.00" },
         { 'distance' => '300m', 'delta' => '' }, { 'distance' => '400m', 'timing' => "4'30.00", 'delta' => '' }]
      )
      expect(lt4['_meta']['warnings']).to include(a_string_matching(/relay sub-lap times left out/))
    end

    it 'never takes a split covering two legs for a leg time (a 100 m split of a 4x50 printed without its 50 m one)' do
      laps = pdf_laps([100, '51.39', nil])
      lt4 = write(pdf_document(events: [pdf_event('4x50 m Stile Libero Femmine', [pdf_result(rank: '1', team: 'Nuoto Prova', timing: '1:45.15', category: '120-159',
                                                                                             swimmers: members, laps:)])],
                               meeting:))
      expect(first_results(lt4).first['laps'].map { |lap| lap.except('swimmer') }).to eq(
        [{ 'distance' => '50m', 'delta' => '' }, { 'distance' => '100m', 'timing' => '51.39', 'delta' => '' },
         { 'distance' => '150m', 'delta' => '' }, { 'distance' => '200m', 'timing' => "1'45.15", 'delta' => '' }]
      )
    end

    it 'writes no laps for a relay without members, with a warning' do
      lonely = pdf_result(rank: '1', team: 'Nuoto Prova', timing: '2:20.00', category: '120-159')
      lt4 = write(pdf_document(events: [pdf_event('4x50 m Stile Libero Femmine', [lonely])], meeting:))
      expect(first_results(lt4).first).not_to have_key('laps')
      expect(lt4['_meta']['warnings']).to include(a_string_matching(/relay without members/))
    end
  end

  describe 'team rankings' do
    it 'writes the rows read by Import::TeamScoreExtractor and adds their teams' do
      ranks = [PdfResults::Records::TeamRank.new(rank: '1', team: 'Zeta Nuoto', score: '1.234,50'),
               PdfResults::Records::TeamRank.new(rank: '2', team: nil, score: '10')]
      lt4 = write(pdf_document(events: [], team_rankings: ranks, meeting:))
      expect(lt4['teamRankings']).to eq([{ 'pos' => 1, 'team' => 'Zeta Nuoto', 'overall_score' => '1.234,50' }])
      expect(lt4['teams']).to eq('Zeta Nuoto' => { 'name' => 'Zeta Nuoto' })
      expect(Import::TeamScoreExtractor.extract(lt4)).to eq([{ 'team_key' => 'Zeta Nuoto', 'rank' => 1, 'ind_score' => 0.0, 'overall_score' => 1234.5 }])
    end
  end
end
