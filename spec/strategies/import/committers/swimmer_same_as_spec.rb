# frozen_string_literal: true

require 'rails_helper'

# Meeting 20186 (4° Campionato Italiano Master invernale): the PDF cuts a team name at two widths ('All Round Sport &
# Wellne' on the relay rows, '... Wellnes' on the individual ones), both bound to one team in Phase 2, so a new
# swimmer who swam both comes under two Phase 3 keys (names from FFaker). The second insert failed on the DB key 'name_and_year' and rolled
# the commit back; now the second key takes the id of the first (0.20.12).
RSpec.describe Import::Committers::Swimmer do
  let(:season) do
    FactoryBot.create(:season, season_type_id: GogglesDb::SeasonType::MAS_FIN_ID, begin_date: Date.new(2026, 10, 1),
                               end_date: Date.new(2027, 9, 30))
  end
  let(:category) { FactoryBot.create(:category_type, season:, code: 'M20', age_begin: 20, age_end: 24) }
  let(:team) { FactoryBot.create(:team) }
  # (two surnames: no clash with a swimmer of the test DB on the unique key name + year)
  let(:last_name) { "#{FFaker::NameIT.last_name} #{FFaker::NameIT.last_name}".upcase }
  let(:first_name) { FFaker::NameIT.first_name }
  let(:short_team) { 'All Round Sport & Wellne' }
  let(:long_team) { 'All Round Sport & Wellnes' }
  let(:short_key) { "F|#{last_name}|#{first_name}|2006|#{short_team}" }
  let(:long_key) { "F|#{last_name}|#{first_name}|2006|#{long_team}" }
  let(:stats) { Hash.new(0).merge(errors: []) }
  let(:sql_log) { [] }
  let(:logger) { instance_double(Import::PhaseCommitLogger, log_success: true, log_validation_error: true, log_operation: true) }
  let(:team_committer) { Import::Committers::Team.new(stats:, logger:, sql_log:) }
  let(:committer) { described_class.new(stats:, logger:, sql_log:, team_committer:) }

  def swimmer_hash(key, swimmer_id: nil, gender: 'F')
    { 'key' => key, 'swimmer_id' => swimmer_id, 'last_name' => last_name, 'first_name' => first_name, 'complete_name' => "#{last_name} #{first_name}",
      'year_of_birth' => 2006, 'gender_type_code' => gender }
  end

  before(:each) do
    team_committer.store_id(short_team, team.id)
    team_committer.store_id(long_team, team.id)
  end

  it 'creates one swimmer for two keys whose teams resolve to the same team' do
    first_id = committer.commit(swimmer_hash(short_key))

    expect { committer.commit(swimmer_hash(long_key)) }.not_to change(GogglesDb::Swimmer, :count)
    expect(committer.resolve_id(long_key)).to eq(first_id)
    expect(stats).to include(swimmers_created: 1, swimmers_same_as: 1)
    expect(sql_log.last).to start_with("-- Swimmer ID=#{first_id}: '#{long_key}' is the same swimmer as '#{short_key}'")
  end

  it 'gives a new key the id of a key bound to an existing swimmer' do
    existing = FactoryBot.create(:swimmer, last_name:, first_name: first_name.upcase, complete_name: "#{last_name} #{first_name.upcase}", year_of_birth: 2006,
                                           gender_type: GogglesDb::GenderType.female)
    committer.commit(swimmer_hash(short_key, swimmer_id: existing.id))

    expect { committer.commit(swimmer_hash(long_key)) }.not_to change(GogglesDb::Swimmer, :count)
    expect(committer.resolve_id(long_key)).to eq(existing.id)
  end

  it 'lets the badge committer find the badge of the first key for the second one' do
    affiliation = FactoryBot.create(:team_affiliation, team:, season:)
    affiliation_committer = Import::Committers::TeamAffiliation.new(team_committer:, season_id: season.id, stats:, logger:, sql_log:)
    categories_cache = PdfResults::CategoriesCache.new(season, category_types: [category])
    meeting = GogglesDb::Meeting.new(header_date: Date.new(2026, 12, 6))
    badge_committer = Import::Committers::Badge.new(swimmer_committer: committer, team_committer:, team_affiliation_committer: affiliation_committer,
                                                    categories_cache:, season_id: season.id, meeting:, stats:, logger:, sql_log:)
    committer.commit(swimmer_hash(short_key))
    committer.commit(swimmer_hash(long_key))

    first_badge = badge_committer.commit('swimmer_key' => short_key, 'team_key' => short_team, 'category_type_id' => category.id, 'number' => '?')
    second_badge = badge_committer.commit('swimmer_key' => long_key, 'team_key' => long_team, 'category_type_id' => category.id, 'number' => '?')

    expect(second_badge).to eq(first_badge)
    expect(GogglesDb::Badge.find(first_badge)).to have_attributes(team_id: team.id, team_affiliation_id: affiliation.id)
  end

  it 'still inserts both when the two teams resolve to two teams (homonyms; the DB key refuses the second)' do
    team_committer.store_id(long_team, FactoryBot.create(:team).id)
    committer.commit(swimmer_hash(short_key))

    expect { committer.commit(swimmer_hash(long_key)) }.to raise_error(ActiveRecord::RecordNotUnique)
    expect(stats[:swimmers_same_as]).to eq(0)
  end

  # (0.20.44) The card's year, not the key's: a yearless relay key the operator gave another year is another swimmer.
  context 'with a yearless relay key' do
    let(:yearless_key) { "|#{last_name}|#{first_name}||#{long_team}" }

    it 'inserts it as another swimmer when its card has another year' do
      committer.commit(swimmer_hash(short_key))

      expect { committer.commit(swimmer_hash(yearless_key).merge('year_of_birth' => 2001)) }.to change(GogglesDb::Swimmer, :count).by(1)
      expect(stats.values_at(:swimmers_created, :swimmers_same_as)).to eq([2, 0])
    end

    it 'gives it the id of the whole key when its card has the same year or none' do
      first_id = committer.commit(swimmer_hash(short_key))

      expect { committer.commit(swimmer_hash(yearless_key)) }.not_to change(GogglesDb::Swimmer, :count)
      expect(committer.commit(swimmer_hash(yearless_key.sub('||', '| |')).merge('year_of_birth' => nil))).to eq(first_id)
    end
  end

  # (0.20.49) a yearless key bound to a DB swimmer, its card year blank: the DB row keeps its year, and that year is the
  # one the fold compares, so a later key of the same name printed with another year is another swimmer
  it 'keeps the DB year of a bound yearless key whose card year is blank in the same-swimmer fold' do
    existing = FactoryBot.create(:swimmer, last_name:, first_name: first_name.upcase, complete_name: "#{last_name} #{first_name.upcase}", year_of_birth: 2006,
                                           gender_type: GogglesDb::GenderType.female)
    bound_key = "|#{last_name}|#{first_name}||#{short_team}"
    committer.commit(swimmer_hash(bound_key, swimmer_id: existing.id).merge('year_of_birth' => nil))
    other_key = "F|#{last_name}|#{first_name}|2001|#{long_team}"

    expect { committer.commit(swimmer_hash(other_key).merge('year_of_birth' => 2001)) }.to change(GogglesDb::Swimmer, :count).by(1)
    expect(committer.resolve_id(other_key)).not_to eq(existing.id)
  end

  # (0.20.44 review) two keys printed with the same year: a year corrected on the first card is the swimmer's
  it 'creates one swimmer for two keys printed with the same year when the first card corrects it' do
    first_id = committer.commit(swimmer_hash(short_key).merge('year_of_birth' => 2005))

    expect { committer.commit(swimmer_hash(long_key)) }.not_to change(GogglesDb::Swimmer, :count)
    expect(committer.resolve_id(long_key)).to eq(first_id)
  end

  it 'does not take the id of a key of the other gender' do
    committer.commit(swimmer_hash(short_key))

    expect { committer.commit(swimmer_hash(long_key.sub('F|', 'M|'), gender: 'M')) }.to raise_error(ActiveRecord::RecordNotUnique)
  end

  # 0.20.35: one NEW swimmer printed whole in one event and cut by the column width in another (Christmas Swim 2026).
  describe 'a new swimmer printed whole and cut by the column width' do
    let(:whole_first) do
      names = []
      names << FFaker::NameIT.first_name.upcase.delete("'") while names.join(' ').length < 20
      names.join(' ')
    end
    let(:cut_first) { whole_first[0, whole_first.length - 3].strip }
    let(:whole_key) { "F|#{last_name}|#{whole_first}|2006|#{long_team}" }
    let(:cut_key) { "F|#{last_name}|#{cut_first}|2006|#{long_team}" }

    def named_hash(key, first)
      { 'key' => key, 'swimmer_id' => nil, 'last_name' => last_name, 'first_name' => first, 'complete_name' => "#{last_name} #{first}",
        'year_of_birth' => 2006, 'gender_type_code' => 'F' }
    end

    it 'creates one swimmer, with the whole name, when the whole key comes first' do
      whole_id = committer.commit(named_hash(whole_key, whole_first))

      expect { committer.commit(named_hash(cut_key, cut_first)) }.not_to change(GogglesDb::Swimmer, :count)
      expect(committer.resolve_id(cut_key)).to eq(whole_id)
      expect(GogglesDb::Swimmer.find(whole_id).complete_name).to eq("#{last_name} #{whole_first}")
    end

    it 'creates one swimmer and gives it the whole name when the cut key comes first (the update in the SQL log)' do
      cut_id = committer.commit(named_hash(cut_key, cut_first))

      expect { committer.commit(named_hash(whole_key, whole_first)) }.not_to change(GogglesDb::Swimmer, :count)
      expect(committer.resolve_id(whole_key)).to eq(cut_id)
      expect(GogglesDb::Swimmer.find(cut_id)).to have_attributes(first_name: whole_first, complete_name: "#{last_name} #{whole_first}")
      expect(sql_log.join("\n")).to match(/UPDATE `swimmers`.*#{Regexp.escape(whole_first)}.*WHERE `id`\s*=\s*#{cut_id};/m)
    end

    it 'does not fail when the operator gave the cut card the whole name (one swimmer, no duplicate key)' do
      whole_id = committer.commit(named_hash(whole_key, whole_first))

      expect { committer.commit(named_hash(cut_key, whole_first)) }.not_to change(GogglesDb::Swimmer, :count)
      expect(committer.resolve_id(cut_key)).to eq(whole_id)
    end

    # (0.20.35 review fixes)
    context 'when the cut key is bound to a DB swimmer' do
      let!(:existing) do
        FactoryBot.create(:swimmer, last_name:, first_name: cut_first, complete_name: "#{last_name} #{cut_first}", year_of_birth: 2006,
                                    gender_type: GogglesDb::GenderType.female)
      end

      before(:each) { committer.commit(named_hash(cut_key, cut_first).merge('swimmer_id' => existing.id)) }

      it "gives the whole key its id on the operator's answer, and never renames it" do
        expect { committer.commit(named_hash(whole_key, whole_first).merge('alias_of' => cut_key)) }.not_to change(GogglesDb::Swimmer, :count)
        expect(committer.resolve_id(whole_key)).to eq(existing.id)
        expect(existing.reload.complete_name).to eq("#{last_name} #{cut_first}")
        expect(sql_log.join("\n")).not_to include('UPDATE `swimmers`')
      end

      it "inserts the whole key without the operator's answer (no fold onto a DB swimmer by the cut alone)" do
        expect { committer.commit(named_hash(whole_key, whole_first)) }.to change(GogglesDb::Swimmer, :count).by(1)
        expect(existing.reload.complete_name).to eq("#{last_name} #{cut_first}")
      end
    end

    it "keeps two swimmers on the operator's 'two swimmers' answer, stored on the card committed first" do
      whole_id = committer.commit(named_hash(whole_key, whole_first).merge('not_twin_of' => [cut_key]))

      expect { committer.commit(named_hash(cut_key, cut_first)) }.to change(GogglesDb::Swimmer, :count).by(1)
      expect(committer.resolve_id(cut_key)).not_to eq(whole_id)
      expect(GogglesDb::Swimmer.find(whole_id).complete_name).to eq("#{last_name} #{whole_first}")
    end
  end

  describe 'Import::Committers::Main#commit_order' do
    it 'commits the bound swimmers first, then the new ones with a gender, in the source order' do
      swimmers = [{ 'key' => 'a' }, { 'key' => 'b', 'gender_type_code' => 'F' }, { 'key' => 'c', 'swimmer_id' => 7 }, { 'key' => 'd', 'gender_type_code' => 'M' }]
      main = Import::Committers::Main.allocate

      expect(main.send(:commit_order, swimmers).pluck('key')).to eq(%w[c b d a])
    end

    it 'commits a card the operator called the same swimmer as another (alias_of) after the other ones (0.20.35)' do
      swimmers = [{ 'key' => 'a', 'gender_type_code' => 'F', 'alias_of' => 'b' }, { 'key' => 'b', 'gender_type_code' => 'F' }, { 'key' => 'c' }]
      main = Import::Committers::Main.allocate

      expect(main.send(:commit_order, swimmers).pluck('key')).to eq(%w[b c a])
    end
  end
end
