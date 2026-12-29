# frozen_string_literal: true

require 'rails_helper'

RSpec.describe SyncCupToLocal do
  let(:badge) { FactoryBot.create(:badge) }
  let(:affiliation) { badge.team_affiliation }
  let(:cup) do
    FactoryBot.create(:goggle_cup, team: affiliation.team, season_year: 2026, description: 'Test Cup', swimmers_ids: '5,6',
                                   end_date: Date.new(2027, 6, 30))
  end
  let(:ranking_json) do
    { 'swimmer_ids' => [5, 6], 'no_duplicated_events' => false, 'data' => { 'base_timings' => {}, 'scores' => {} } }.to_json
  end

  # The 'sync' block as the API sends it: the rows as JSON (dates, times and decimals as text).
  def sync_answer(cup_changes: {}, badge_changes: {}, affiliation_changes: {})
    answer = { 'goggle_cup' => cup.attributes.merge(cup_changes.stringify_keys),
               'team_affiliation' => affiliation.attributes.merge(affiliation_changes.stringify_keys),
               'badges' => [badge.attributes.merge(badge_changes.stringify_keys)] }
    JSON.parse(answer.to_json)
  end

  # One more badge row of the answer: the local badge with the given changes.
  def badge_row(changes)
    JSON.parse(badge.attributes.merge(changes.stringify_keys).to_json)
  end

  def free_badge_id
    GogglesDb::Badge.maximum(:id) + 10
  end

  # Number of SQL statements run by the block.
  def queries_of(&)
    count = 0
    ActiveSupport::Notifications.subscribed(->(*) { count += 1 }, 'sql.active_record', &)
    count
  end

  # The same answer with +count+ more badges of the affiliation, all equal to the local rows.
  def with_more_badges(answer, count)
    more = FactoryBot.create_list(:badge, count, team_affiliation: affiliation, category_type: badge.category_type)
    answer.merge('badges' => answer['badges'] + JSON.parse(more.map(&:attributes).to_json))
  end

  describe '.call' do
    it 'copies the cup, the affiliation and the badges of the answer into the local DB' do
      answer = sync_answer(cup_changes: { ranking_data: ranking_json, published: true }, badge_changes: { number: 'A-123' },
                           affiliation_changes: { name: 'Renamed Swimming Team' })
      expect(described_class.call(answer)).to eq(cup)
      expect(cup.reload).to have_attributes(ranking_data: ranking_json, published: true, end_date: Date.new(2027, 6, 30))
      expect(badge.reload.number).to eq('A-123')
      expect(affiliation.reload.name).to eq('Renamed Swimming Team')
    end

    # (The usual outcome of a save that enlists a swimmer without a badge: the server makes the badge.)
    it 'creates a badge the local DB does not hold yet, under the id of the answer' do
      swimmer = FactoryBot.create(:swimmer)
      new_id = free_badge_id
      answer = sync_answer
      answer['badges'] << badge_row(id: new_id, swimmer_id: swimmer.id, number: 'NEW-1')
      copy = described_class.new(answer)
      expect { copy.call }.to change(GogglesDb::Badge, :count).by(1)
      expect(GogglesDb::Badge.find(new_id)).to have_attributes(swimmer_id: swimmer.id, team_affiliation_id: affiliation.id)
      expect(copy.id_changes).to be_empty
      expect(copy).to be_clean
    end

    # (The same swimmer and affiliation under another id: a row made on both sides, as by a local commit not pushed yet.)
    it 'gives a local badge the id it has in the answer, and reports the change: the old id may still be in use locally' do
      local_id = badge.id
      remote_id = free_badge_id
      copy = described_class.new(sync_answer(badge_changes: { id: remote_id }))
      expect { copy.call }.not_to change(GogglesDb::Badge, :count)
      expect(GogglesDb::Badge.find_by(id: local_id)).to be_nil
      expect(GogglesDb::Badge.find(remote_id).swimmer_id).to eq(badge.swimmer_id)
      expect(copy.id_changes).to eq([{ table: 'badges', from: local_id, to: remote_id }])
      expect(copy).not_to be_clean
    end

    it 'copies a badge whose id was held by a local row that has just taken another id' do
      other = FactoryBot.create(:swimmer)
      remote_id = free_badge_id
      answer = sync_answer(badge_changes: { id: remote_id })
      answer['badges'] << badge_row(swimmer_id: other.id)
      described_class.call(answer)
      expect(GogglesDb::Badge.find(remote_id).swimmer_id).to eq(badge.swimmer_id)
      expect(GogglesDb::Badge.find(badge.id).swimmer_id).to eq(other.id)
    end

    # (One id used on both sides for different rows: the server made its badge while a local commit, not pushed yet,
    # made another. Overwriting would hand the results of the local swimmer to the swimmer of the answer.)
    it 'refuses to overwrite a local badge that holds the id of the answer for another swimmer, and copies nothing' do
      other = FactoryBot.create(:swimmer)
      answer = sync_answer(cup_changes: { swimmers_ids: '5,6,7' }, badge_changes: { swimmer_id: other.id })
      expect { described_class.call(answer) }.to raise_error(SyncCupToLocal::IdCollision, /badges #{badge.id}/)
      expect(badge.reload.swimmer_id).not_to eq(other.id)
      expect(cup.reload.swimmers_ids).to eq('5,6')
    end

    it 'refuses to overwrite a local affiliation that holds the id of the answer for another team' do
      answer = sync_answer(affiliation_changes: { team_id: FactoryBot.create(:team).id })
      expect { described_class.call(answer) }.to raise_error(SyncCupToLocal::IdCollision, /team_affiliations #{affiliation.id}/)
      expect(affiliation.reload.team_id).to eq(cup.team_id)
    end

    # (Every cup call answers all the badges of the affiliation, over a hundred for a large team: saving each one
    # again took thousands of queries.)
    it 'leaves alone the rows that already equal the answer, however many they are' do
      answer = sync_answer(cup_changes: { ranking_data: ranking_json })
      larger = with_more_badges(answer, 3)
      described_class.call(larger)
      expect(cup.reload.ranking_data).to eq(ranking_json)
      expect(queries_of { described_class.call(larger) }).to eq(queries_of { described_class.call(answer) })
    end
  end

  describe '.in_step?' do
    it 'is true once the answer is in the local DB' do
      answer = sync_answer(cup_changes: { ranking_data: ranking_json }, badge_changes: { number: 'A-123' })
      expect(described_class.in_step?(answer)).to be(false)
      described_class.call(answer)
      expect(described_class.in_step?(answer)).to be(true)
    end

    # (After a publish the API answers the row it holds in memory: 'published_key' still has its value from before.)
    it 'takes no account of a generated column, which each DB computes by itself' do
      answer = sync_answer(cup_changes: { published: true })
      expect(answer['goggle_cup']).to include('published' => true, 'published_key' => nil)
      described_class.call(answer)
      expect(cup.reload.published_key).to be_present
      expect(described_class.in_step?(answer)).to be(true)
    end

    it 'reads the rows of each table at once, however many they are' do
      answer = sync_answer
      larger = with_more_badges(answer, 3)
      expect(queries_of { described_class.in_step?(larger) }).to eq(queries_of { described_class.in_step?(answer) })
      expect(described_class.in_step?(larger)).to be(true)
    end

    it 'is false while the local cup differs from the answer' do
      expect(described_class.in_step?(sync_answer)).to be(true)
      expect(described_class.in_step?(sync_answer(cup_changes: { swimmers_ids: '5,6,7' }))).to be(false)
    end

    it 'is false while the affiliation of the answer differs locally' do
      expect(described_class.in_step?(sync_answer(affiliation_changes: { name: 'Renamed Swimming Team' }))).to be(false)
    end

    it 'is false while a badge of the answer differs locally or is missing' do
      expect(described_class.in_step?(sync_answer(badge_changes: { number: 'A-123' }))).to be(false)
      expect(described_class.in_step?(sync_answer(badge_changes: { id: GogglesDb::Badge.maximum(:id) + 10 }))).to be(false)
    end

    it 'takes no account of the timestamps and of the lock version, which the copy leaves alone' do
      changes = { updated_at: '2026-12-29T18:00:00.000Z', created_at: '2020-01-01T00:00:00.000Z', lock_version: 99 }
      expect(described_class.in_step?(sync_answer(cup_changes: changes, badge_changes: changes))).to be(true)
    end

    it 'is false for an answer without a cup' do
      expect(described_class.in_step?(nil)).to be(false)
      expect(described_class.in_step?('goggle_cup' => nil, 'badges' => [])).to be(false)
    end
  end

  describe '#clean?' do
    it 'is true for a copy that left the local rows equal to the answer without changing any id' do
      copy = described_class.new(sync_answer(cup_changes: { ranking_data: ranking_json }))
      expect(copy).not_to be_clean
      copy.call
      expect(copy).to be_clean
    end
  end
end
