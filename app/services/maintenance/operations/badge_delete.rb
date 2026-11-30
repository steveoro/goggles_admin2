# frozen_string_literal: true

module Maintenance
  module Operations
    #
    # = Maintenance::Operations::BadgeDelete ('badge.delete')
    #
    # Deletes a badge nothing references (Maintenance::BadgeReferences), e.g. a badge created in advance for a
    # GoggleCup that the swimmer never used after changing team. Own SQL, no strategy: one DELETE guarded by a
    # NOT EXISTS condition per table with a badge_id column and by the GoggleCup enlistment
    # (BadgeReferences.guard_sql), so a remote replay deletes nothing when production gained a reference after the
    # local copy was taken; same wrapper as MeetingSetCancelled. The plan is blocked when any reference exists locally
    # (rows per table, Data-Fix staging rows, a cup enlisting the swimmer).
    #
    # Params: badge_id. Confirmation: the checkbox.
    # Fixes: badges.duplicate.sure / .possible, only when the finding payload lists deletable badges ('deletable_ids',
    # written by Health::Checks::Badges): one Fix button per deletable badge (.fix_buttons).
    #
    class BadgeDelete < Maintenance::Operation
      self.key = 'badge.delete'
      self.confirmation = :confirm
      self.outbox_kind = 'purge'
      self.health_group = 'badges'
      self.fixes = %w[badges.duplicate.sure badges.duplicate.possible].freeze
      self.bumps_db_generation = true

      # Max length of a team name in a Fix button label.
      TEAM_NAME_LENGTH = 30

      param :badge_id, :integer, lookup: :badge

      validates :badge_id, presence: true

      class << self
        # The first deletable badge of the finding.
        def params_from_finding(finding)
          { 'badge_id' => deletable_ids_of(finding).first }.compact
        end

        # Only findings listing deletable badges.
        def offer_for?(finding)
          super && deletable_ids_of(finding).any?
        end

        # One button per deletable badge, e.g. "Delete badge 226862 (COOPERNUOTO, M35)" (team and category from the
        # payload 'badges' entries), with its badge_id.
        def fix_buttons(finding)
          entries = Array(payload_of(finding)['badges']).grep(Hash).index_by { |entry| entry['id'].to_i }
          deletable_ids_of(finding).map do |id|
            { 'label' => button_label(id, entries.fetch(id, {})), 'params' => { 'badge_id' => id } }
          end
        end

        # The payload 'deletable_ids' of the finding (positive Integers, in payload order).
        def deletable_ids_of(finding)
          Array(payload_of(finding)['deletable_ids']).map(&:to_i).select(&:positive?).uniq
        end

        private

        def button_label(id, entry)
          details = [entry['team_name'].to_s.truncate(TEAM_NAME_LENGTH), entry['category_code'].to_s].compact_blank.join(', ')
          return I18n.t('maintenance.operations.badge_delete.label', id:) if details.empty?

          I18n.t('maintenance.operations.badge_delete.fix_label_for', id:, details:)
        end
      end

      def file_base = "purge_badge-#{badge_id}"

      def season_id = badge&.season_id

      def subject = ['badge', badge_id]

      def label = I18n.t('maintenance.operations.badge_delete.label', id: badge_id)

      protected

      def build_plan
        return blank_plan(errors: [I18n.t('maintenance.errors.not_found', what: 'Badge', id: badge_id)]) unless badge

        counts = BadgeReferences.counts([badge.id]).fetch(badge.id, {})
        cups = BadgeReferences.cups_for(badge)
        blank_plan(subjects: [{ 'type' => 'badge', 'id' => badge.id }], summary: summary(counts, cups),
                   errors: reference_errors(counts) + cup_errors(cups), sql_lines: wrap(delete_statement))
      end

      private

      def badge
        return @badge if defined?(@badge)

        @badge = badge_id && GogglesDb::Badge.find_by(id: badge_id)
      end

      # One error per table using the badge (the staging tables with their own text).
      def reference_errors(counts)
        counts.map do |table, count|
          text = BadgeReferences::STAGING_TABLES.include?(table) ? 'staging' : 'referenced'
          I18n.t("maintenance.operations.badge_delete.errors.#{text}", table:, count:)
        end
      end

      def cup_errors(cups)
        cups.map do |cup|
          I18n.t('maintenance.operations.badge_delete.errors.goggle_cup', id: cup.id, name: cup.description, year: cup.season_year)
        end
      end

      def summary(counts, cups) # rubocop:disable Metrics/AbcSize
        swimmer = badge.swimmer
        {
          'badge_id' => badge.id, 'swimmer_id' => badge.swimmer_id,
          'swimmer' => swimmer && "#{swimmer.complete_name} (#{swimmer.year_of_birth})", 'season_id' => badge.season_id,
          'team_id' => badge.team_id, 'team' => badge.team&.name, 'category' => badge.category_type&.code, 'number' => badge.number,
          'entry_time_type' => entry_time_type_text, 'references' => counts.values.sum, 'row_counts' => counts.presence,
          'goggle_cups' => cups.map { |cup| { 'id' => cup.id, 'description' => cup.description, 'season_year' => cup.season_year } }.presence
        }.compact
      end

      # E.g. "G (gogglecup)": a GoggleCup-provisioned badge.
      def entry_time_type_text
        type = badge.entry_time_type
        return unless type

        name = GogglesDb::EntryTimeType::INSTANCE_VAR_NAMES[type.id] if type.id.to_i.positive?
        [type.code, name && "(#{name})"].compact.join(' ')
      end

      # The DELETE with its guard, one condition per line.
      def delete_statement
        lines = ["DELETE FROM `badges` WHERE `id` = #{badge.id.to_i}", *BadgeReferences.guard_sql(badge)]
        lines[0...-1] + ["#{lines.last};"]
      end

      # Same wrapper as MeetingSetCancelled (and SeasonBoard::CalendarLinker).
      def wrap(statements)
        [
          "-- Data health, delete badge: season_id=#{season_id}, badge_id=#{badge.id}, swimmer_id=#{badge.swimmer_id}, team_id=#{badge.team_id}\r\n",
          'SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";', 'SET AUTOCOMMIT = 0;', 'START TRANSACTION;', "--\r\n",
          *statements, "\r\n--\r\n", 'COMMIT;'
        ]
      end
    end
  end
end
