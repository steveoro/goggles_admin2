# frozen_string_literal: true

# = SyncCupToLocal
#
# Upserts the "sync" payload returned by the GoggleCupManage API endpoints
# (save/compute/publish/unpublish responses and GET /goggle_cup_manage/:id/sync)
# into the local staging DB, so the local mirror of the remote GoggleCup row --
# plus the remotely-provisioned TeamAffiliation and Badges -- stays in sync
# without having to re-download the whole dump.
#
# Rows are matched by primary key first, then by their natural unique key (so a
# local row holding a different id for the same remote entity adopts the remote
# id). The remote row is authoritative: all writable columns are overwritten.
#
# (0.41.0) Two things the copy no longer does in silence, both signs of a row made on each side on its own (a local
# commit not pushed yet, next to a badge the server made for the cup):
# - a local badge or affiliation that holds the id of a payload row for ANOTHER swimmer, team or season is not
#   overwritten: IdCollision is raised and nothing is copied (the results of the local row would pass to the other);
# - a local row that takes the id it has in the payload is listed in #id_changes: local rows may still use the old id.
#
# #in_step? tells whether the local rows equal the payload, #clean? whether the copy also changed no id: a cup call
# whose copy is clean is no remote-only write for the DB sync check (GogglesCupController marks it:
# Ops::RemoteWrite#mirrored!).
#
class SyncCupToLocal
  READ_ONLY_COLUMNS = %w[created_at updated_at lock_version].freeze

  # A local row holds the id of a payload row for another swimmer, team or season (see the class notes).
  class IdCollision < ActiveRecord::ActiveRecordError; end

  # Upserts the given +sync+ Hash; returns the local GogglesDb::GoggleCup row.
  def self.call(sync)
    new(sync).call
  end

  # True when the local cup, affiliation and badges equal the given +sync+ Hash on every column it carries, but
  # READ_ONLY_COLUMNS (which .call leaves alone). False without a cup in the payload. Never writes.
  def self.in_step?(sync)
    new(sync).in_step?
  end

  # The local rows that took the id they have in the payload, by #call: Hashes { table:, from:, to: }.
  attr_reader :id_changes

  def initialize(sync)
    @sync = sync.is_a?(Hash) ? sync : {}
    @id_changes = []
  end

  def call
    cup = nil
    GogglesDb::GoggleCup.transaction do
      upsert_rows(GogglesDb::TeamAffiliation, [@sync['team_affiliation']], natural_key: %w[season_id team_id])
      upsert_rows(GogglesDb::Badge, Array(@sync['badges']), natural_key: %w[team_affiliation_id swimmer_id])
      cup = upsert_cup(@sync['goggle_cup'])
    end
    cup
  end

  # The local rows equal the payload and no local row had to change id: the local DB holds what the call wrote.
  def clean?
    id_changes.empty? && in_step?
  end

  def in_step?
    return false if @sync['goggle_cup'].blank?

    same_rows?(GogglesDb::GoggleCup, [@sync['goggle_cup']]) &&
      same_rows?(GogglesDb::TeamAffiliation, [@sync['team_affiliation']]) &&
      same_rows?(GogglesDb::Badge, Array(@sync['badges']))
  end

  private

  # The local rows having the ids of the payload +rows+, by id: one query, without the default scope of the model
  # (every cup call answers all the badges of the affiliation, over a hundred for a large team).
  def local_rows(klass, rows)
    klass.unscoped.where(id: rows.pluck('id')).index_by(&:id)
  end

  # Writes the payload +rows+ of +klass+ that differ from the local ones (0.41.0: a row that already equals the
  # payload is left alone; saving each badge again took thousands of queries).
  def upsert_rows(klass, rows, natural_key:)
    rows = rows.compact_blank
    return if rows.empty?

    local = local_rows(klass, rows)
    rows.each do |attrs|
      record = local[attrs['id']]
      refuse_collision!(record, attrs, natural_key) if record
      next if record && same_values?(record, attrs)

      record ||= row_by_natural_key(klass, attrs, natural_key, local)
      record.assign_attributes(attrs.except(*READ_ONLY_COLUMNS))
      record.save!
    end
  end

  # The local row holding the id of the payload row +attrs+ must be the same row: same swimmer and affiliation for a
  # badge, same team and season for an affiliation.
  def refuse_collision!(record, attrs, natural_key)
    local_key = record.attributes.slice(*natural_key)
    remote_key = attrs.slice(*natural_key).to_h { |column, value| [column, record.class.type_for_attribute(column).cast(value)] }
    return if local_key == remote_key

    raise IdCollision, "#{record.class.table_name} #{record.id}: the local row is another one (#{describe_key(local_key)}; " \
                       "on the server #{describe_key(remote_key)}), nothing was copied"
  end

  def describe_key(key)
    key.map { |column, value| "#{column} #{value}" }.join(', ')
  end

  # The local row with the natural key of +attrs+, or a new one. A local row found under another id takes the id of
  # the payload: the change is listed in #id_changes, and its old id is free for the rows that follow.
  def row_by_natural_key(klass, attrs, natural_key, local)
    record = klass.find_or_initialize_by(attrs.slice(*natural_key))
    return record unless record.persisted?

    @id_changes << { table: klass.table_name, from: record.id, to: attrs['id'] }
    local.delete(record.id)
    record
  end

  # Every payload row of +klass+ has a local row with its id and its values.
  def same_rows?(klass, rows)
    rows = rows.compact_blank
    return true if rows.empty?

    local = local_rows(klass, rows)
    rows.all? { |attrs| local[attrs['id']] && same_values?(local[attrs['id']], attrs) }
  end

  # The local +record+ holds the values of the payload row +attrs+, type-cast by the model (the payload gives dates,
  # times and decimals as text). Left out: READ_ONLY_COLUMNS and the generated columns, which each DB computes from
  # the other columns (the API answers the value they had before its change: 'goggle_cups.published_key' after a
  # publish).
  def same_values?(record, attrs)
    klass = record.class
    (attrs.keys - skipped_columns(klass)).all? do |column|
      record[column] == klass.type_for_attribute(column).cast(attrs[column])
    end
  end

  def skipped_columns(klass)
    @skipped_columns ||= {}
    @skipped_columns[klass] ||= READ_ONLY_COLUMNS + klass.columns.select(&:virtual?).map(&:name)
  end

  def upsert_cup(attrs)
    return if attrs.blank?

    cup = GogglesDb::GoggleCup.find_by(id: attrs['id']) ||
          GogglesDb::GoggleCup.find_or_initialize_by(
            attrs.slice('team_id', 'season_year', 'description')
          )
    cup.assign_attributes(attrs.except(*READ_ONLY_COLUMNS))
    unpublish_local_siblings(cup) if cup.published?
    cup.save!
    cup
  end

  # The remote publish! already reset the sibling cups of the same (team, year),
  # but the payload carries only this cup: mirror the reset locally first, or
  # the unique published_key index rejects the save.
  def unpublish_local_siblings(cup)
    siblings = GogglesDb::GoggleCup.where(team_id: cup.team_id, season_year: cup.season_year, published: true)
    siblings = siblings.where.not(id: cup.id_in_database) if cup.persisted?
    siblings.update_all(published: false) # rubocop:disable Rails/SkipsModelValidations
  end
end
