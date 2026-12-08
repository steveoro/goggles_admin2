# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Import::Solvers::SwimmerSolver do
  # Use existing season from test DB (no creation needed)
  let(:season) { GogglesDb::Season.find(242) }

  def write_json(tmpdir, name, hash)
    path = File.join(tmpdir, name)
    File.write(path, JSON.pretty_generate(hash))
    path
  end

  def default_phase3_path(src)
    dir = File.dirname(src)
    base = File.basename(src, File.extname(src))
    File.join(dir, "#{base}-phase3.json")
  end

  it 'builds phase3 from LT4 swimmers dictionary (seeding)' do
    Dir.mktmpdir do |tmp|
      src = write_json(tmp, 'meeting-l4.json', {
                         'layoutType' => 4,
                         'swimmers' => [
                           'M|DOE|JOHN|1970|Team X',
                           { 'last_name' => 'ROSSI', 'first_name' => 'Mario', 'year_of_birth' => 1980, 'gender' => 'M', 'team' => 'Team Y' }
                         ]
                       })

      described_class.new(season:).build!(source_path: src, lt_format: 4)

      phase3 = default_phase3_path(src)
      expect(File).to exist(phase3)
      data = JSON.parse(File.read(phase3))['data']
      keys = data['swimmers'].map { |h| h['key'] }
      # New format: gender prefix when known, leading pipe when unknown, team token when present
      expect(keys).to include('M|DOE|JOHN|1970|Team X')
      expect(keys).to include('M|ROSSI|Mario|1980|Team Y')
      expect(data['badges']).to include(include('swimmer_key' => 'M|DOE|JOHN|1970|Team X', 'team_key' => 'Team X', 'season_id' => season.id))
    end
  end

  it 'splits italian particle surnames in LT2 combined swimmer fields' do
    Dir.mktmpdir do |tmp|
      src = write_json(tmp, 'meeting-l2.json', {
                         'layoutType' => 2,
                         'sections' => [
                           {
                             'fin_sesso' => 'M',
                             'rows' => [
                               { 'swimmer' => 'DE ROSA GABRIELE', 'anno' => 1996, 'team' => 'Rari Nantes Saronno' }
                             ]
                           }
                         ]
                       })

      described_class.new(season:).build!(source_path: src, lt_format: 2)

      phase3 = default_phase3_path(src)
      data = JSON.parse(File.read(phase3))['data']
      swimmer_entry = data['swimmers'].find { |h| h['key'] == 'M|DE ROSA|GABRIELE|1996|Rari Nantes Saronno' }

      expect(swimmer_entry).to be_present
      expect(swimmer_entry['last_name']).to eq('DE ROSA')
      expect(swimmer_entry['first_name']).to eq('GABRIELE')
    end
  end

  it 'builds phase3 from LT4 swimmers hash with key-encoded identity/team' do
    Dir.mktmpdir do |tmp|
      src = write_json(tmp, 'meeting-l4.json', {
                         'layoutType' => 4,
                         'swimmers' => {
                           'M|TOFFOLO|FRANCESCO|2005|ssd Stilelibero - Preganz' => {
                             'complete_name' => 'TOFFOLO FRANCESCO',
                             'year_of_birth' => '2005',
                             'gender_type' => 'M'
                           },
                           'M|GARBIN|GABRIELE|2003|Sisport Spa ssd' => {
                             'complete_name' => 'GARBIN GABRIELE',
                             'year_of_birth' => '2003',
                             'gender_type' => 'M'
                           }
                         }
                       })

      described_class.new(season:).build!(source_path: src, lt_format: 4)

      phase3 = default_phase3_path(src)
      expect(File).to exist(phase3)
      data = JSON.parse(File.read(phase3))['data']

      keys = data['swimmers'].map { |h| h['key'] }
      expect(keys).to include('M|TOFFOLO|FRANCESCO|2005|ssd Stilelibero - Preganz')
      expect(keys).to include('M|GARBIN|GABRIELE|2003|Sisport Spa ssd')

      expect(data['badges']).to include(include('swimmer_key' => 'M|TOFFOLO|FRANCESCO|2005|ssd Stilelibero - Preganz',
                                                'team_key' => 'ssd Stilelibero - Preganz',
                                                'season_id' => season.id))
      expect(data['badges']).to include(include('swimmer_key' => 'M|GARBIN|GABRIELE|2003|Sisport Spa ssd',
                                                'team_key' => 'Sisport Spa ssd',
                                                'season_id' => season.id))
    end
  end

  it 'splits italian particle surnames from ambiguous LT4 key tokens' do
    Dir.mktmpdir do |tmp|
      src = write_json(tmp, 'meeting-l4.json', {
                         'layoutType' => 4,
                         'swimmers' => {
                           'M|DE|ROSA GABRIELE|1996|Rari Nantes Saronno' => {
                             'complete_name' => 'DE ROSA GABRIELE',
                             'year_of_birth' => '1996',
                             'gender_type' => 'M'
                           }
                         }
                       })

      described_class.new(season:).build!(source_path: src, lt_format: 4)

      phase3 = default_phase3_path(src)
      data = JSON.parse(File.read(phase3))['data']
      swimmer_entry = data['swimmers'].find { |h| h['key'] == 'M|DE ROSA|GABRIELE|1996|Rari Nantes Saronno' }

      expect(swimmer_entry).to be_present
      expect(swimmer_entry['last_name']).to eq('DE ROSA')
      expect(swimmer_entry['first_name']).to eq('GABRIELE')
      expect(data['badges']).to include(include('swimmer_key' => 'M|DE ROSA|GABRIELE|1996|Rari Nantes Saronno',
                                                'team_key' => 'Rari Nantes Saronno',
                                                'season_id' => season.id))
    end
  end

  it 'builds phase3 from LT2 sections scan (fallback)' do
    Dir.mktmpdir do |tmp|
      src = write_json(tmp, 'meeting-l2.json', {
                         'layoutType' => 2,
                         'sections' => [
                           { 'fin_sesso' => 'M', 'rows' => [
                             { 'last_name' => 'Neri', 'first_name' => 'Luca', 'year_of_birth' => 1990, 'team' => 'Alpha' },
                             { 'swimmer' => 'VERDI Paolo', 'anno' => 1985, 'team' => 'Beta' },
                             { 'relay' => true, 'team' => 'Alpha' }
                           ] }
                         ]
                       })

      described_class.new(season:).build!(source_path: src, lt_format: 2)

      phase3 = default_phase3_path(src)
      expect(File).to exist(phase3)
      data = JSON.parse(File.read(phase3))['data']
      keys = data['swimmers'].map { |h| h['key'] }
      # New format: gender prefix from section fin_sesso, team token when present
      expect(keys).to include('M|Neri|Luca|1990|Alpha')
      expect(keys).to include('M|VERDI|Paolo|1985|Beta')
      # Badge inferred from team
      expect(data['badges']).to include(include('swimmer_key' => 'M|Neri|Luca|1990|Alpha', 'team_key' => 'Alpha', 'season_id' => season.id))
    end
  end

  it 'builds phase3 from LT2 crawler rows using the name field (FICR/FIN row shape)' do
    Dir.mktmpdir do |tmp|
      src = write_json(tmp, 'meeting-l2.json', {
                         'layoutType' => 2,
                         'sections' => [
                           { 'fin_sesso' => 'F', 'fin_sigla_categoria' => 'M25', 'rows' => [
                             { 'pos' => 1, 'name' => 'FEROLDI ALESSIA', 'year' => '1997', 'sex' => 'F',
                               'team' => 'NUOTO MASTER BRESCIA ASD', 'timing' => '29.83', 'laps' => [] }
                           ] },
                           { 'fin_sesso' => 'M', 'fin_sigla_categoria' => 'M30', 'rows' => [
                             { 'pos' => 1, 'name' => 'DE ROSA GABRIELE', 'year' => '1996', 'sex' => 'M',
                               'team' => 'Rari Nantes Saronno', 'timing' => '28.10', 'laps' => [] }
                           ] }
                         ]
                       })

      described_class.new(season:).build!(source_path: src, lt_format: 2)

      phase3 = default_phase3_path(src)
      data = JSON.parse(File.read(phase3))['data']
      keys = data['swimmers'].map { |h| h['key'] }
      expect(keys).to include('F|FEROLDI|ALESSIA|1997|NUOTO MASTER BRESCIA ASD')
      expect(keys).to include('M|DE ROSA|GABRIELE|1996|Rari Nantes Saronno')
      expect(data['badges'].size).to eq(2)
    end
  end

  describe 'pre-matching pattern (v2.0)' do
    it 'resolves swimmer_id from in-memory built map without DB fallback' do
      solver = described_class.new(season: season)
      solver.instance_variable_set(:@built_swimmer_id_by_key, {
                                     'M|DOE|JOHN|1985|Team X' => 123,
                                     'M|DOE|JOHN|1985' => 123,
                                     '|DOE|JOHN|1985' => 123
                                   })

      allow(GogglesDb::Swimmer).to receive(:find_by)

      expect(solver.send(:find_swimmer_id_by_key, 'M|DOE|JOHN|1985|Team X')).to eq(123)
      expect(solver.send(:find_swimmer_id_by_key, 'M|DOE|JOHN|1985')).to eq(123)
      expect(solver.send(:find_swimmer_id_by_key, 'DOE|JOHN|1985')).to eq(123)
      expect(solver.send(:find_swimmer_id_by_key, 'M|UNKNOWN|PERSON|1980')).to be_nil

      expect(GogglesDb::Swimmer).not_to have_received(:find_by)
    end

    it 'collects fuzzy candidates case-insensitively for mixed-case imported names' do
      swimmer = GogglesDb::Swimmer.where('last_name IS NOT NULL AND first_name IS NOT NULL AND year_of_birth IS NOT NULL').limit(100).sample

      Dir.mktmpdir do |tmp|
        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer.gender_type.code}|#{swimmer.last_name.downcase}|#{swimmer.first_name.downcase}|#{swimmer.year_of_birth}|Team X"
                           ]
                         })

        described_class.new(season:).build!(source_path: src, lt_format: 4)

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']
        swimmer_entry = data['swimmers'].first

        expect(swimmer_entry).to be_present
        fuzzy_ids = Array(swimmer_entry['fuzzy_matches']).map { |m| m['id'] }
        expect(fuzzy_ids).to include(swimmer.id)
      end
    end

    it 'stores swimmer_id when swimmer exists' do
      # Use existing swimmer from test DB
      swimmer = GogglesDb::Swimmer.limit(100).sample

      Dir.mktmpdir do |tmp|
        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => ["#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|Team X"]
                         })

        described_class.new(season:).build!(source_path: src, lt_format: 4)

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']

        # Key now includes gender prefix and team token
        expected_key = "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|Team X"
        swimmer_entry = data['swimmers'].find { |s| s['key'] == expected_key }
        expect(swimmer_entry['swimmer_id']).to eq(swimmer.id)
      end
      # No cleanup needed - using existing DB data
    end

    it 'stores badge_id when badge exists' do # rubocop:disable RSpec/ExampleLength
      # Use existing badge from test DB; create one via FactoryBot if none exist for this season
      badge = GogglesDb::Badge.joins(:team, :swimmer)
                              .where(season_id: season.id)
                              .limit(100)
                              .sample
      unless badge
        cat_type = GogglesDb::CategoryType.where(season_id: season.id).sample ||
                   FactoryBot.create(:category_type, season: season)
        badge = FactoryBot.create(:badge, category_type: cat_type)
      end

      swimmer = badge.swimmer
      team = badge.team

      Dir.mktmpdir do |tmp|
        # Create phase2 with team_id
        phase2_path = File.join(tmp, 'meeting-l4-phase2.json')
        File.write(phase2_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'teams' => [{ 'key' => team.name, 'team_id' => team.id }]
                                                       }
                                                     }))

        # Create phase1 with meeting date for category calculation
        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'meeting' => { 'header_date' => '2025-10-15' }
                                                       }
                                                     }))

        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src,
          lt_format: 4,
          phase1_path: phase1_path,
          phase2_path: phase2_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']

        expected_key = "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
        badge_entry = data['badges'].find do |b|
          b['swimmer_key'] == expected_key
        end

        expect(badge_entry['badge_id']).to eq(badge.id)
        expect(badge_entry['swimmer_id']).to eq(swimmer.id)
        expect(badge_entry['team_id']).to eq(team.id)
      end
    end

    it 'stores category_type_id on badges when category can be calculated' do # rubocop:disable RSpec/ExampleLength
      swimmer = GogglesDb::Swimmer.first
      team = GogglesDb::Team.first
      meeting_date = '2025-10-15'

      Dir.mktmpdir do |tmp|
        # Create phase1 with meeting date (header_date is at data level, not data.meeting)
        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'header_date' => meeting_date
                                                       }
                                                     }))

        # Create phase2 with team_id
        phase2_path = File.join(tmp, 'meeting-l4-phase2.json')
        File.write(phase2_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'teams' => [{ 'key' => team.name, 'team_id' => team.id }]
                                                       }
                                                     }))

        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src,
          lt_format: 4,
          phase1_path: phase1_path,
          phase2_path: phase2_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']

        expected_key = "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
        badge_entry = data['badges'].find do |b|
          b['swimmer_key'] == expected_key
        end

        expect(badge_entry['category_type_id']).to be_a(Integer)
        expect(badge_entry['category_type_id']).to be > 0
        expect(badge_entry['category_type_code']).to be_a(String)
        # Category codes: M## (Master), U## (Under), MA# (100+)
        expect(badge_entry['category_type_code']).to match(/^(M\d{2}|MA\d|U\d{2})$/)
      end
    end

    it 'stores category_type_id on swimmers when category can be calculated' do
      swimmer = GogglesDb::Swimmer.first
      meeting_date = '2025-10-15'

      Dir.mktmpdir do |tmp|
        # Create phase1 with meeting date (header_date is at data level, not data.meeting)
        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'header_date' => meeting_date
                                                       }
                                                     }))

        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|Team X"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src,
          lt_format: 4,
          phase1_path: phase1_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']

        expected_key = "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|Team X"
        swimmer_entry = data['swimmers'].find do |s|
          s['key'] == expected_key
        end

        expect(swimmer_entry['category_type_id']).to be_a(Integer)
        expect(swimmer_entry['category_type_id']).to be > 0
        expect(swimmer_entry['category_type_code']).to be_a(String)
        # Category codes: M## (Master), U## (Under), MA# (100+)
        expect(swimmer_entry['category_type_code']).to match(/^(M\d{2}|MA\d|U\d{2})$/)
      end
    end

    it 'infers gender from high-confidence match and flags as gender_guessed' do
      # Use existing swimmer from test DB - need one with high match potential
      swimmer = GogglesDb::Swimmer.limit(100).sample
      meeting_date = '2025-10-15'

      Dir.mktmpdir do |tmp|
        # Create phase1 with meeting date
        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'header_date' => meeting_date
                                                       }
                                                     }))

        # Simulate swimmer data WITHOUT gender - exact name match should give >=90% confidence
        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             { 'last_name' => swimmer.last_name, 'first_name' => swimmer.first_name, 'year_of_birth' => swimmer.year_of_birth, 'team' => 'Team X' }
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src,
          lt_format: 4,
          phase1_path: phase1_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']

        # Find the swimmer entry - key may have gender prefix if match was high-confidence
        swimmer_entry = data['swimmers'].find do |s|
          s['last_name'] == swimmer.last_name && s['first_name'] == swimmer.first_name
        end

        expect(swimmer_entry).to be_present

        # If high-confidence match found, gender should be guessed and flagged
        if swimmer_entry['swimmer_id'].present?
          expect(swimmer_entry['gender_guessed']).to be(true)
          expect(swimmer_entry['gender_type_code']).to eq(swimmer.gender_type.code)
          # Key should include gender prefix
          expect(swimmer_entry['key']).to start_with("#{swimmer.gender_type.code}|")
          # Match percentage should be below 90 to appear in "needs review" filter
          expect(swimmer_entry['match_percentage']).to eq(89.9)
        else
          # No high-confidence match found - stays unmatched
          expect(swimmer_entry['gender_guessed']).to be(false)
          expect(swimmer_entry['gender_type_code']).to be_blank
        end
      end
    end

    it 'sets similar_on_team when a different similar swimmer exists on the same team' do # rubocop:disable RSpec/ExampleLength,RSpec/MultipleExpectations
      # Use existing badge for swimmer A on team T
      badge_a = GogglesDb::Badge.joins(:team, :swimmer)
                                .where(season_id: season.id)
                                .limit(100)
                                .sample
      unless badge_a
        cat_type = GogglesDb::CategoryType.where(season_id: season.id).sample ||
                   FactoryBot.create(:category_type, season: season)
        badge_a = FactoryBot.create(:badge, category_type: cat_type)
        badge_a.swimmer.update_column(:complete_name, "#{badge_a.swimmer.last_name} #{badge_a.swimmer.first_name}")
      end

      swimmer_a = badge_a.swimmer
      team = badge_a.team

      # Create swimmer B: same last name + similar first name, same YOB/gender, same team.
      # JW distance between "LAST FIRST" and "LAST FIRSTX" is high (~0.95) but < 1.0.
      swimmer_b = FactoryBot.create(:swimmer,
                                    last_name: swimmer_a.last_name,
                                    first_name: "#{swimmer_a.first_name}X",
                                    year_of_birth: swimmer_a.year_of_birth,
                                    gender_type: swimmer_a.gender_type)
      swimmer_b.update_column(:complete_name, "#{swimmer_b.last_name} #{swimmer_b.first_name}")
      FactoryBot.create(:badge,
                        swimmer: swimmer_b, team: team,
                        season: season, category_type: badge_a.category_type)

      Dir.mktmpdir do |tmp|
        phase2_path = File.join(tmp, 'meeting-l4-phase2.json')
        File.write(phase2_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'teams' => [{ 'key' => team.name, 'team_id' => team.id }]
                                                       }
                                                     }))

        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => { 'header_date' => '2025-10-15' }
                                                     }))

        # Import with swimmer A's exact name.
        # - Fuzzy match auto-assigns to swimmer A (exact/near-exact match)
        # - Cross-ref finds swimmer B on same team (JW ~0.95, different ID)
        # - Post-filter keeps B (ID != A) → similar_on_team stays true
        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer_a.gender_type.code}|#{swimmer_a.last_name}|#{swimmer_a.first_name}|#{swimmer_a.year_of_birth}|#{team.name}"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src, lt_format: 4,
          phase1_path: phase1_path, phase2_path: phase2_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']
        expected_key = "#{swimmer_a.gender_type.code}|#{swimmer_a.last_name}|#{swimmer_a.first_name}|#{swimmer_a.year_of_birth}|#{team.name}"
        swimmer_entry = data['swimmers'].find { |s| s['key'] == expected_key }

        expect(swimmer_entry).to be_present
        expect(swimmer_entry['swimmer_id']).to eq(swimmer_a.id)
        # similar_on_team should be true because swimmer B (different ID) is on the same team
        expect(swimmer_entry['similar_on_team']).to be(true)
        expect(swimmer_entry['team_cross_ref']).to be_present
        expect(swimmer_entry['team_cross_ref']['candidates']).to be_an(Array)
        # Cross-ref candidates should include swimmer B (not swimmer A, which was auto-assigned)
        candidate_ids = swimmer_entry['team_cross_ref']['candidates'].map { |c| c['id'] }
        expect(candidate_ids).to include(swimmer_b.id)
        expect(candidate_ids).not_to include(swimmer_a.id)
        # Cross-ref candidates should include matching_team_id for tooltip display
        xref_candidate = swimmer_entry['team_cross_ref']['candidates'].find { |c| c['id'] == swimmer_b.id }
        expect(xref_candidate['matching_team_id']).to eq(team.id)
        # Fuzzy matches should be sorted by weight (highest first)
        fuzzy = swimmer_entry['fuzzy_matches'] || []
        weights = fuzzy.map { |m| m['weight'] }
        expect(weights).to eq(weights.sort.reverse)
      end
    end

    it 'clears similar_on_team when the only cross-ref candidate matches the auto-assigned swimmer' do # rubocop:disable RSpec/ExampleLength
      # Use an existing swimmer with a badge for this season
      badge = GogglesDb::Badge.joins(:team, :swimmer)
                              .where(season_id: season.id)
                              .limit(100)
                              .sample
      unless badge
        cat_type = GogglesDb::CategoryType.where(season_id: season.id).sample ||
                   FactoryBot.create(:category_type, season: season)
        badge = FactoryBot.create(:badge, category_type: cat_type)
        badge.swimmer.update_column(:complete_name, "#{badge.swimmer.last_name} #{badge.swimmer.first_name}")
      end

      swimmer = badge.swimmer
      team = badge.team

      Dir.mktmpdir do |tmp|
        phase2_path = File.join(tmp, 'meeting-l4-phase2.json')
        File.write(phase2_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'teams' => [{ 'key' => team.name, 'team_id' => team.id }]
                                                       }
                                                     }))

        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => { 'header_date' => '2025-10-15' }
                                                     }))

        # Use the EXACT swimmer name (will auto-assign to this swimmer, and cross-ref
        # should only find this same swimmer => post-filter clears similar_on_team)
        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src, lt_format: 4,
          phase1_path: phase1_path, phase2_path: phase2_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']
        expected_key = "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
        swimmer_entry = data['swimmers'].find { |s| s['key'] == expected_key }

        expect(swimmer_entry).to be_present
        expect(swimmer_entry['swimmer_id']).to eq(swimmer.id)
        # Post-assignment filter should have cleared similar_on_team since
        # the only cross-ref candidate IS the auto-assigned swimmer
        expect(swimmer_entry['similar_on_team']).to be(false)
        expect(swimmer_entry['team_cross_ref']).to be_nil
      end
    end

    it 'does not set similar_on_team when no team is available' do
      Dir.mktmpdir do |tmp|
        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => ['M|UNKNOWN|PERSON|1985']
                         })

        described_class.new(season:).build!(source_path: src, lt_format: 4)

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']
        swimmer_entry = data['swimmers'].find { |s| s['key'] == 'M|UNKNOWN|PERSON|1985' }

        expect(swimmer_entry).to be_present
        expect(swimmer_entry['similar_on_team']).to be(false)
      end
    end

    it 'stores nil badge_id when badge does not exist (new badge)' do
      # Use swimmer that definitely doesn't have a badge for this season
      swimmer = GogglesDb::Swimmer.first
      team = GogglesDb::Team.last # Different team to avoid conflicts

      Dir.mktmpdir do |tmp|
        # Create phase2 with team_id
        phase2_path = File.join(tmp, 'meeting-l4-phase2.json')
        File.write(phase2_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'teams' => [{ 'key' => team.name, 'team_id' => team.id }]
                                                       }
                                                     }))

        # Create phase1 with meeting date
        phase1_path = File.join(tmp, 'meeting-l4-phase1.json')
        File.write(phase1_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'meeting' => { 'header_date' => '2025-10-15' }
                                                       }
                                                     }))

        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src,
          lt_format: 4,
          phase1_path: phase1_path,
          phase2_path: phase2_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']

        expected_key = "#{swimmer.gender_type.code}|#{swimmer.last_name}|#{swimmer.first_name}|#{swimmer.year_of_birth}|#{team.name}"
        badge_entry = data['badges'].find do |b|
          b['swimmer_key'] == expected_key
        end

        # Should be nil (new badge to create)
        expect(badge_entry['badge_id']).to be_nil
      end
    end

    it 'prefers team-matching numbered swimmer over perfect-name swimmer when source team matches numbered badge' do # rubocop:disable RSpec/ExampleLength
      # BORRELLI-style case: two swimmers with identical name but different teams
      # Source has "BORRELLI ANNA" on Team A, DB has "BORRELLI ANNA" on Team B and "BORRELLI ANNA 2" on Team A
      # Should prefer "BORRELLI ANNA 2" because source team (Team A) matches that swimmer's badge history

      swimmer_a = GogglesDb::Swimmer.limit(100).sample
      team_a = GogglesDb::Team.limit(100).sample
      team_b = GogglesDb::Team.where.not(id: team_a.id).limit(100).sample

      # Create numbered swimmer with badge on team_a (matching source team)
      swimmer_b = FactoryBot.create(:swimmer,
                                    last_name: swimmer_a.last_name,
                                    first_name: swimmer_a.first_name,
                                    year_of_birth: swimmer_a.year_of_birth,
                                    gender_type: swimmer_a.gender_type,
                                    complete_name: "#{swimmer_a.last_name} #{swimmer_a.first_name} 2")
      cat_type = GogglesDb::CategoryType.where(season_id: season.id).sample ||
                 FactoryBot.create(:category_type, season: season)
      FactoryBot.create(:badge, swimmer: swimmer_b, team: team_a, season: season, category_type: cat_type)

      # Create badge for swimmer_a on team_b (different team)
      FactoryBot.create(:badge, swimmer: swimmer_a, team: team_b, season: season, category_type: cat_type)

      Dir.mktmpdir do |tmp|
        phase2_path = File.join(tmp, 'meeting-l4-phase2.json')
        File.write(phase2_path, JSON.pretty_generate({
                                                       '_meta' => {},
                                                       'data' => {
                                                         'teams' => [
                                                           { 'key' => team_a.name, 'team_id' => team_a.id },
                                                           { 'key' => team_b.name, 'team_id' => team_b.id }
                                                         ]
                                                       }
                                                     }))

        src = write_json(tmp, 'meeting-l4.json', {
                           'layoutType' => 4,
                           'swimmers' => [
                             "#{swimmer_a.gender_type.code}|#{swimmer_a.last_name}|#{swimmer_a.first_name}|#{swimmer_a.year_of_birth}|#{team_a.name}"
                           ]
                         })

        described_class.new(season:).build!(
          source_path: src, lt_format: 4,
          phase1_path: nil, phase2_path: phase2_path
        )

        phase3 = default_phase3_path(src)
        data = JSON.parse(File.read(phase3))['data']
        expected_key = "#{swimmer_a.gender_type.code}|#{swimmer_a.last_name}|#{swimmer_a.first_name}|#{swimmer_a.year_of_birth}|#{team_a.name}"
        swimmer_entry = data['swimmers'].find { |s| s['key'] == expected_key }

        expect(swimmer_entry).to be_present
        # Should prefer swimmer_b (numbered swimmer on matching team) over swimmer_a
        expect(swimmer_entry['swimmer_id']).to eq(swimmer_b.id)
        # similar_on_team may be false if the only cross-ref candidate IS the auto-assigned swimmer
        # (post-assignment filter clears it to avoid confusion)
      end
    end
  end

  # Meeting 20158 (2026-12-08): the twin DODARO MATTEO (not in the DB) was auto-assigned at 82.6% to his brother
  # DODARO ANDREA's id, already bound at 100% to ANDREA's key; their results then went to one swimmer.
  describe 'one existing swimmer id for one source swimmer' do
    # The fuzzy finder's domain (Swimmer.for_name) finds a namesake through MATCH(last_name) AGAINST, a FULLTEXT search
    # that can't see the rows created inside the spec transaction: the same last name hit is added here.
    before(:each) do
      allow(GogglesDb::Swimmer).to receive(:for_name).and_wrap_original do |original, name|
        original.call(name).or(GogglesDb::Swimmer.where(last_name: name.to_s.split.first))
      end
    end

    # (the meeting's real names: the fuzzy fallback reproduces its 82.6% match; the test DB names are anonymized)
    def create_db_swimmer(last_name, first_name, year, gender)
      FactoryBot.create(:swimmer, last_name:, first_name:, complete_name: "#{last_name} #{first_name}", year_of_birth: year,
                                  gender_type: GogglesDb::GenderType.send(gender))
    end

    def build_phase3(keys)
      Dir.mktmpdir do |tmp|
        src = write_json(tmp, 'meeting-l4.json', { 'layoutType' => 4, 'swimmers' => keys })
        described_class.new(season:).build!(source_path: src, lt_format: 4)
        return JSON.parse(File.read(default_phase3_path(src)))['data']
      end
    end

    it 'keeps the id on the exact match and releases the twin of the same team for review' do
      andrea = create_db_swimmer('DODARO', 'ANDREA', 2002, :male)
      andrea_key = 'M|DODARO|ANDREA|2002|Team Twins'
      matteo_key = 'M|DODARO|MATTEO|2002|Team Twins'

      data = build_phase3([andrea_key, matteo_key])

      andrea_entry = data['swimmers'].find { |row| row['key'] == andrea_key }
      matteo_entry = data['swimmers'].find { |row| row['key'] == matteo_key }
      expect(andrea_entry['swimmer_id']).to eq(andrea.id)
      expect(matteo_entry['swimmer_id']).to be_nil
      expect(matteo_entry).to include('first_name' => 'MATTEO', 'complete_name' => 'DODARO MATTEO', 'shared_id_released' => andrea_key)
      expect(matteo_entry['fuzzy_matches'].pluck('id')).to include(andrea.id)
      expect(DataFix::ReviewRules.swimmer_needs_review?(matteo_entry)).to be(true)
      matteo_badge = data['badges'].find { |badge| badge['swimmer_key'] == matteo_key }
      expect(matteo_badge).to include('swimmer_id' => nil, 'badge_id' => nil)
    end

    it 'releases a similar name of another team bound to the same id' do
      carlotta = create_db_swimmer('REVIGLIO', 'CARLOTTA', 1983, :female)
      carlotta_key = 'F|REVIGLIO|CARLOTTA|1983|Team A'
      chiara_key = 'F|Reviglio|Chiara|1983|Team B'

      data = build_phase3([carlotta_key, chiara_key])

      expect(data['swimmers'].to_h { |row| [row['key'], row['swimmer_id']] }).to eq(carlotta_key => carlotta.id, chiara_key => nil)
    end

    it 'keeps the id on every key of one source swimmer (a relay leg printed without gender)' do
      andrea = create_db_swimmer('DODARO', 'ANDREA', 2002, :male)

      data = build_phase3(['M|DODARO|ANDREA|2002|Team Twins', '|DODARO|ANDREA|2002|Team Twins'])

      expect(data['swimmers'].pluck('swimmer_id').uniq).to eq([andrea.id])
    end
  end
end
