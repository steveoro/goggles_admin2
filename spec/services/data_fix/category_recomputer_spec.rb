# frozen_string_literal: true

require 'rails_helper'

RSpec.describe DataFix::CategoryRecomputer do
  let(:season) { instance_double(GogglesDb::Season, id: 242) }
  let(:categories_cache) { instance_double(PdfResults::CategoriesCache) }
  let(:temp_dir) { Dir.mktmpdir }
  let(:source_path) { File.join(temp_dir, 'meeting-l4.json') }
  let(:progress) { [] }

  after(:each) do
    FileUtils.rm_rf(temp_dir)
  end

  def write_source(payload)
    File.write(source_path, JSON.pretty_generate(payload))
  end

  # A season cache with the relay bands 80-99 .. 240-279 and the undivided '000-999' (no DB rows).
  def relay_categories_cache
    bands = [[80, 99], [100, 119], [120, 159], [160, 199], [200, 239], [240, 279]].each_with_index.map do |(age_begin, age_end), idx|
      { 'id' => 1770 + idx, 'code' => format('%<b>d-%<e>d', b: age_begin, e: age_end), 'age_begin' => age_begin, 'age_end' => age_end, 'relay' => true }
    end
    undivided = { 'id' => 1790, 'code' => '000-999', 'age_begin' => 0, 'age_end' => 999, 'relay' => true, 'undivided' => true }
    PdfResults::CategoriesCache.new(GogglesDb::Season.new(id: 242), category_types: bands + [undivided])
  end

  def relay_payload(category, laps)
    { 'layoutType' => 4,
      'swimmers' => [{ 'key' => 'F|DOE|JANE|1956|TEAM', 'last_name' => 'DOE', 'first_name' => 'JANE', 'year_of_birth' => 1956, 'gender_type_code' => 'F' }],
      'events' => [{ 'relay' => true, 'eventCode' => '4X50SL', 'eventLength' => '4X50',
                     'results' => [{ 'relay' => true, 'category' => category, 'laps' => laps }] }] }
  end

  def recompute_relay(category, laps)
    write_source(relay_payload(category, laps))
    allow(Import::CategoryComputer).to receive(:compute_category).and_return([70, 'M70'])
    result = described_class.new(source_path:, season:, meeting_date: '2026-06-29', categories_cache: relay_categories_cache).call
    [JSON.parse(File.read(source_path)).dig('events', 0, 'results', 0, 'category'), result]
  end

  # (0.10.128: a relay without a printed category gets the band of its members' age sum, Import::RelayCategory)
  it 'recomputes swimmer, individual and relay result categories and preserves a numbered backup' do
    write_source(recompute_payload)
    allow(Import::CategoryComputer).to receive(:compute_category).and_return([70, 'M70'])

    result = described_class.new(
      source_path: source_path,
      season: season,
      meeting_date: '2025-06-24',
      categories_cache: relay_categories_cache,
      progress: ->(message, current, total) { progress << [message, current, total] }
    ).call

    updated = JSON.parse(File.read(source_path))
    backup = JSON.parse(File.read(File.join(temp_dir, 'meeting-l4.orig.json')))

    expect(updated['swimmers'].first['category']).to eq('M70')
    expect(updated['events'].first['results'].first['category']).to eq('M70')
    expect(updated['events'].last['results'].first['category']).to eq('240-279') # (ages 69 + 75 + 70 + 65 in 2025)
    expect(backup['swimmers'].first['category']).to eq('M65')
    expect(result[:swimmer_categories_changed]).to eq(1)
    expect(result[:result_categories_changed]).to eq(2) # individual + relay
    expect(progress).to eq([['Recomputing swimmer categories', 1, 1]])
  end

  def recompute_payload
    {
      'layoutType' => 4,
      'swimmers' => [
        {
          'key' => 'F|DOE|JANE|1956|TEAM',
          'last_name' => 'DOE',
          'first_name' => 'JANE',
          'year_of_birth' => 1956,
          'gender_type_code' => 'F',
          'category' => 'M65'
        }
      ],
      'events' => [
        { 'relay' => false, 'results' => [{ 'swimmer' => 'F|DOE|JANE|1956|TEAM', 'category' => 'M65' }] },
        { 'relay' => true, 'results' => [{
          'relay' => true, 'category' => nil, 'laps' => [
            { 'distance' => '50m', 'swimmer' => 'F|DOE|JANE|1956|TEAM' },
            { 'distance' => '100m', 'swimmer' => 'M|ROSSI|MARIO|1950|TEAM' },
            { 'distance' => '150m', 'swimmer' => 'F|SMITH|ANN|1955|TEAM' },
            { 'distance' => '200m', 'swimmer' => 'M|BROWN|BOB|1960|TEAM' }
          ]
        }] }
      ]
    }
  end

  it 'accepts a non-empty LT4 swimmer dictionary' do
    write_source(
      'layoutType' => 4,
      'swimmers' => {
        'F|DOE|JANE|1956|TEAM' => {
          'lastName' => 'DOE', 'firstName' => 'JANE', 'gender' => 'F', 'year' => '1956', 'category' => 'M65'
        }
      }
    )
    allow(Import::CategoryComputer).to receive(:compute_category).and_return([70, 'M70'])

    result = described_class.new(
      source_path: source_path,
      season: season,
      meeting_date: '2025-06-24',
      categories_cache: categories_cache
    ).call

    expect(JSON.parse(File.read(source_path)).dig('swimmers', 'F|DOE|JANE|1956|TEAM', 'category')).to eq('M70')
    expect(result[:swimmers_processed]).to eq(1)
  end

  it 'preserves a Go&Swim M60 result when recomputing a 2026-27 FIN Master swimmer' do
    fin_season = FactoryBot.create(
      :season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID,
               begin_date: Date.new(2026, 10, 1), end_date: Date.new(2027, 9, 30)
    )
    m55 = FactoryBot.create(:category_type, season: fin_season, code: 'M55', age_begin: 55, age_end: 59)
    m60 = FactoryBot.create(:category_type, season: fin_season, code: 'M60', age_begin: 60, age_end: 64)
    swimmer_key = 'M|RICCHI|MATTEO|1967|MANTOVA NUOTO MASTER ASD'
    write_source(
      'layoutType' => 4,
      'swimmers' => {
        swimmer_key => { 'lastName' => 'RICCHI', 'firstName' => 'MATTEO', 'gender' => 'M', 'year' => 1967 }
      },
      'events' => [{ 'relay' => false, 'results' => [
        { 'swimmer' => swimmer_key, 'category' => 'M60', 'source_category' => 'M60' }
      ] }]
    )

    result = described_class.new(
      source_path:, season: fin_season, meeting_date: '2026-11-22',
      categories_cache: PdfResults::CategoriesCache.new(fin_season, category_types: [m55, m60])
    ).call

    updated = JSON.parse(File.read(source_path))
    expect(updated.dig('swimmers', swimmer_key, 'category')).to eq('M60')
    expect(updated.dig('events', 0, 'results', 0)).to include('category' => 'M60', 'source_category' => 'M60')
    expect(result[:result_categories_changed]).to eq(0)
    expect(result[:swimmer_categories_changed]).to eq(1)
  end

  it 'recomputes relay category using swimmer index fallback when lap key lacks YOB' do
    write_source(
      'layoutType' => 4,
      'swimmers' => [
        {
          'key' => '|SALA|LUCA|2003|TEAM',
          'last_name' => 'SALA',
          'first_name' => 'LUCA',
          'year_of_birth' => 2003,
          'gender_type_code' => 'M',
          'category' => 'M25'
        }
      ],
      'events' => [
        { 'relay' => true, 'results' => [{
          'relay' => true, 'category' => nil, 'laps' => [
            { 'distance' => '50m', 'swimmer' => 'F|MARGIOTTA|ALICE|2004|TEAM' },
            { 'distance' => '100m', 'swimmer' => '|SALA|LUCA||TEAM' },
            { 'distance' => '150m', 'swimmer' => 'M|SEMPRINI|TOMMASO|2003|TEAM' },
            { 'distance' => '200m', 'swimmer' => 'F|CAMPORINI|ELISA|2004|TEAM' }
          ]
        }] }
      ]
    )
    allow(Import::CategoryComputer).to receive(:compute_category).and_return([70, 'M70'])

    result = described_class.new(
      source_path: source_path,
      season: season,
      meeting_date: '2026-06-29',
      categories_cache: relay_categories_cache
    ).call

    updated = JSON.parse(File.read(source_path))
    expect(updated['events'].first['results'].first['category']).to eq('80-99') # (ages 22 + 23 + 23 + 22)
    expect(result[:result_categories_changed]).to eq(1)
    expect(result[:skipped_categories]).to be_empty
  end

  # (0.10.128: an invalid printed category no member year can replace is left unresolved, null: Phase 5 blocks it)
  it 'leaves a relay unresolved (null) when its printed category is invalid and a member year cannot be resolved' do
    laps = [
      { 'distance' => '50m', 'swimmer' => 'F|UNKNOWN|PERSON||TEAM' }, { 'distance' => '100m', 'swimmer' => '|MISSING|YOB||TEAM' },
      { 'distance' => '150m', 'swimmer' => 'M|SEMPRINI|TOMMASO|2003|TEAM' }, { 'distance' => '200m', 'swimmer' => 'F|CAMPORINI|ELISA|2004|TEAM' }
    ]

    category, result = recompute_relay('M60', laps)

    expect(category).to be_nil
    expect(result[:result_categories_changed]).to eq(1)
    expect(result[:skipped_categories].size).to eq(1)
    expect(result[:skipped_categories].first).to include(reason: 'unresolved_swimmer_yob', printed: 'M60')
  end

  describe 'the relay category rule (Import::RelayCategory: printed wins, computed only without one)' do
    let(:laps) do # (ages 22 + 23 + 23 + 22 = 90 in 2026: the 80-99 band)
      [
        { 'distance' => '50m', 'swimmer' => 'F|MARGIOTTA|ALICE|2004|TEAM' }, { 'distance' => '100m', 'swimmer' => 'M|SALA|LUCA|2003|TEAM' },
        { 'distance' => '150m', 'swimmer' => 'M|SEMPRINI|TOMMASO|2003|TEAM' }, { 'distance' => '200m', 'swimmer' => 'F|CAMPORINI|ELISA|2004|TEAM' }
      ]
    end

    it 'keeps a printed band of the season even when the members sum to another one (never overwritten)' do
      category, result = recompute_relay('120-159', laps)

      expect(category).to eq('120-159')
      expect(result).to include(result_categories_changed: 0, unchanged_categories: 1) # (the relay; the swimmer gets its category)
    end

    it "keeps a printed shorthand as printed (FIN's '80X')" do
      expect(recompute_relay('80X', laps).first).to eq('80X')
    end

    it 'keeps the undivided category only because the source prints it' do
      expect(recompute_relay('000-999', laps).first).to eq('000-999')
    end

    it 'computes the band of the members when nothing valid is printed' do
      expect([recompute_relay(nil, laps).first, recompute_relay('*', laps).first]).to eq(%w[80-99 80-99])
    end

    it 'never maps a relay without members to the undivided catch-all: an invalid printed code becomes null, a null one stays null' do
      invalid, invalid_result = recompute_relay('*', [])
      missing, missing_result = recompute_relay(nil, [])

      expect([invalid, missing]).to eq([nil, nil])
      expect(invalid_result[:result_categories_changed]).to eq(1)
      expect(missing_result[:result_categories_changed]).to eq(0)
      expect(missing_result[:skipped_categories]).to contain_exactly(include(scope: 'relay_result', reason: 'no_swimmer_keys_in_laps'))
    end
  end

  it 'rejects a missing or empty swimmers array before creating a backup' do
    write_source('layoutType' => 4, 'events' => [])

    expect do
      described_class.new(
        source_path: source_path,
        season: season,
        meeting_date: '2025-06-24',
        categories_cache: categories_cache
      ).call
    end.to raise_error(described_class::InvalidSource)

    expect(File.exist?(File.join(temp_dir, 'meeting-l4.orig.json'))).to be false
    expect(JSON.parse(File.read(source_path))).not_to have_key('orig')
  end

  # (0.20.27: the resolver marks a FICR crawl once its categories follow Data-Fix's rule)
  describe 'with meta:' do
    let(:mark) { { 'category_rule' => 'year_of_birth' } }

    def recompute_with_mark(meta)
      allow(Import::CategoryComputer).to receive(:compute_category).and_return([65, 'M65'])
      described_class.new(source_path:, season:, meeting_date: '2026-11-08', categories_cache:, meta: mark).call
                     .tap { expect(JSON.parse(File.read(source_path))['_meta']).to include(meta) }
    end

    it 'merges the meta into _meta and writes the file even when no category changes' do
      write_source(recompute_payload.except('events').merge('_meta' => { 'retry_needed' => false }))

      result = recompute_with_mark(mark.merge('retry_needed' => false))

      expect(result).to include(swimmer_categories_changed: 0, result_categories_changed: 0)
      expect(result[:backup_path]).to eq(File.join(temp_dir, 'meeting-l4.orig.json'))
      expect(JSON.parse(File.read(result[:backup_path])).dig('_meta', 'category_rule')).to be_nil
    end

    # (0.20.28: a FICR crawl row no subcategory returned has no category: Data-Fix computes it)
    it 'fills a blank individual category when asked, and leaves it blank when not' do
      payload = recompute_payload.merge('events' => [{ 'relay' => false, 'results' => [{ 'swimmer' => 'F|DOE|JANE|1956|TEAM', 'category' => nil }] }])
      allow(Import::CategoryComputer).to receive(:compute_category).and_return([70, 'M70'])

      write_source(payload)
      described_class.new(source_path:, season:, meeting_date: '2026-11-08', categories_cache:).call
      expect(JSON.parse(File.read(source_path)).dig('events', 0, 'results', 0, 'category')).to be_nil

      write_source(payload)
      result = described_class.new(source_path:, season:, meeting_date: '2026-11-08', categories_cache:, fill_blank: true).call
      expect(JSON.parse(File.read(source_path)).dig('events', 0, 'results', 0, 'category')).to eq('M70')
      expect(result[:result_categories_changed]).to eq(1)
    end

    it 'writes nothing when the meta is already there and no category changes' do
      write_source(recompute_payload.except('events').merge('_meta' => mark))
      before_content = File.read(source_path)

      result = recompute_with_mark(mark)

      expect(result[:backup_path]).to be_nil
      expect(File.read(source_path)).to eq(before_content)
      expect(Dir.glob(File.join(temp_dir, '*.orig*.json'))).to be_empty
    end
  end
end
