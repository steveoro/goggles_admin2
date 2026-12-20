# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

RSpec.describe PdfResults::Regress::Summary, type: :strategy do
  subject(:summary) { described_class.call(result) }

  let(:dir) { Dir.mktmpdir('pdf-regress-summary-') }
  let(:last) { FFaker::NameIT.last_name.upcase }
  let(:first) { FFaker::NameIT.first_name }
  let(:other_last) { FFaker::NameIT.last_name.upcase }
  let(:key) { "M|#{last}|#{first}|1978|Team A" }
  let(:other_key) { "M|#{other_last}|Ugo|1980|Team A" }
  let(:lt4) do
    {
      'layoutType' => 4, 'seasonId' => 242,
      'swimmers' => {
        key => { 'lastName' => last, 'firstName' => first, 'gender' => 'M', 'year' => 1978, 'team' => 'Team A' },
        other_key => { 'lastName' => other_last, 'firstName' => 'Ugo', 'gender' => 'M', 'year' => 1980, 'team' => 'Team A' }
      },
      'events' => [
        {
          'eventCode' => '100SL', 'eventGender' => 'M', 'relay' => false,
          'results' => [
            { 'ranking' => 1, 'swimmer' => key, 'gender' => 'M', 'team' => 'Team A', 'timing' => "1'02.34", 'category' => 'M45',
              'disqualified' => false, 'standard_points' => 812.5,
              'laps' => [{ 'distance' => '50m', 'timing' => '29.80' }, { 'distance' => '100m', 'timing' => "1'02.34" }] },
            { 'swimmer' => other_key, 'team' => 'Team A', 'timing' => "1'05.10", 'category' => 'M45', 'disqualified' => true,
              'disqualification_notes' => 'Partenza anticipata', 'status' => 'SQ' }
          ]
        },
        {
          'eventCode' => '4X50SL', 'eventGender' => 'X', 'relay' => true,
          'results' => [
            { 'relay' => true, 'ranking' => 1, 'team' => 'Team B', 'timing' => "2'01.00", 'category' => '160-199', 'gender' => 'X',
              'disqualified' => false, 'heat' => 2, 'lane' => 4,
              'laps' => (1..4).map { |leg| { 'distance' => "#{leg * 50}m", 'swimmer' => "X|LEG#{leg}|A|1970|Team B" } } }
          ]
        }
      ],
      '_meta' => { 'source' => 'pdf_profile', 'profile' => 'fin', 'profile_version' => 4 }
    }
  end
  let(:lt4_path) { File.join(dir, 'x-res-lt4.json').tap { |path| File.write(path, JSON.generate(lt4)) } }
  let(:report) do
    { 'events' => 2, 'results' => 3, 'relays' => 1, 'errors' => 0, 'warnings' => 1, 'flags' => { 'lap_sum' => 1 }, 'ok' => true }
  end
  let(:result) do
    PdfResults::Extraction::Result.new(status: :ok, message: 'extracted', lt4_path:, profile_id: 'fin', report:)
  end

  after(:each) { FileUtils.rm_rf(dir) }

  it 'keeps the status, the profile, the counts and the flags' do
    expect(summary).to include('status' => 'ok', 'profile' => 'fin', 'profile_version' => 4,
                               'counts' => { 'events' => 2, 'results' => 3, 'relays' => 1, 'errors' => 0, 'warnings' => 1 },
                               'flags' => { 'lap_sum' => 1 })
    expect(summary).not_to have_key('message')
  end

  it 'summarises an individual row with its swimmer from the dictionary, leaving out the empty keys' do
    expect(summary['rows'].first).to match('event' => '100SL', 'gender' => 'M', 'category' => 'M45', 'rank' => 1,
                                           'name' => "#{last} #{first}", 'year' => 1978, 'team' => 'Team A',
                                           'timing' => "1'02.34", 'disqualified' => false, 'points' => 812.5, 'laps' => 2,
                                           'lap_digest' => match(/\A\h{10}\z/))
  end

  it 'keeps a digest of the laps that changes with a lap time and with the swimmer of a relay leg', :aggregate_failures do
    digests = lambda do |data|
      path = File.join(dir, "#{SecureRandom.hex(4)}-lt4.json").tap { |file| File.write(file, JSON.generate(data)) }
      described_class.call(result.with(lt4_path: path))['rows'].pluck('lap_digest')
    end
    before = digests.call(lt4)
    faster = lt4.deep_dup.tap { |data| data['events'][0]['results'][0]['laps'][0]['timing'] = '29.70' }
    swapped = lt4.deep_dup.tap { |data| data['events'][1]['results'][0]['laps'][3]['swimmer'] = 'X|OTHER|B|1971|Team B' }
    expect(before).to match([be_present, nil, be_present])
    expect(digests.call(lt4)).to eq(before)
    faster_digests = digests.call(faster)
    expect(faster_digests[0]).not_to eq(before[0])
    expect(faster_digests.drop(1)).to eq(before.drop(1))
    swapped_digests = digests.call(swapped)
    expect(swapped_digests[2]).not_to eq(before[2])
    expect(swapped_digests.first(2)).to eq(before.first(2))
  end

  it "takes the event's gender for a row without one, and keeps the outcome" do
    expect(summary['rows'][1]).to include('gender' => 'M', 'name' => "#{other_last} Ugo", 'status' => 'SQ', 'disqualified' => true,
                                          'timing' => "1'05.10", 'notes' => 'Partenza anticipata')
    expect(summary['rows'][1]).not_to have_key('rank')
  end

  it 'summarises a relay by its team, with its swimmer count' do
    expect(summary['rows'].last).to match('event' => '4X50SL', 'gender' => 'X', 'category' => '160-199', 'rank' => 1, 'heat' => 2,
                                          'name' => 'Team B', 'team' => 'Team B', 'timing' => "2'01.00", 'disqualified' => false,
                                          'laps' => 4, 'swimmers' => 4, 'lap_digest' => match(/\A\h{10}\z/))
  end

  it 'keeps the status and the message of an extraction that failed, with no rows' do
    failed = PdfResults::Extraction::Result.new(status: :failed, message: 'boom', lt4_path: nil, profile_id: nil, report: nil)
    expect(described_class.call(failed)).to eq('status' => 'failed', 'message' => 'boom', 'rows' => [])
  end

  it 'keeps the message of a PDF no profile reads' do
    none = PdfResults::Extraction::Result.new(status: :no_profile, message: 'no layout profile', lt4_path: '/nowhere.json',
                                              profile_id: nil, report: nil)
    expect(described_class.call(none)).to eq('status' => 'no_profile', 'message' => 'no layout profile', 'rows' => [])
  end

  it 'keeps only the file name of a PDF path in the message of an extraction that failed' do
    failed = PdfResults::Extraction::Result.new(status: :failed, message: 'PDF refused (outside): /home/x/crawler/data/pdfs/242/2025-03-15-A res.pdf; ' \
                                                                          'pdftotext: /tmp/a/b.PDF',
                                                lt4_path: nil, profile_id: nil, report: nil)
    expect(described_class.call(failed)['message']).to eq('PDF refused (outside): 2025-03-15-A res.pdf; pdftotext: b.PDF')
  end
end
