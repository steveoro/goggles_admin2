# frozen_string_literal: true

module Maintenance
  #
  # = Maintenance::SeasonOrMeetingScope
  #
  # The scope of an operation that works on whole seasons or on one meeting (included by
  # Maintenance::Operations::ResultsNoShowUnflag and Maintenance::Operations::ProgramsSweep), from three params:
  # - season_id: one season (with the season lookup on the form);
  # - meeting_id: one meeting; with season_id, the meeting must belong to that season;
  # - season_list: more seasons, ids separated by commas or spaces, added to season_id (never with meeting_id).
  # At least one of them. The lookups and their errors, and what follows from the scope: #season_id (nil when the run
  # spans several seasons), #health_season_ids, #subject, #label, the meetings to scan, the scope facts of the summary,
  # the console title and the SQL header.
  #
  # The including operation declares no other param before these three (form order: season, meeting, season list)
  # and provides the texts 'maintenance.operations.<i18n_key>.label_season', '.label_seasons', '.label_meeting' and
  # '.errors.{no_target,other_season}'.
  #
  module SeasonOrMeetingScope
    extend ActiveSupport::Concern

    # A season list: positive ids separated by commas, semicolons or spaces.
    SEASON_LIST_FORMAT = /\A\s*\d+(?:[\s,;]+\d+)*[\s,;]*\z/

    included do
      param :season_id, :integer, lookup: :season
      param :meeting_id, :integer, lookup: :meeting
      param :season_list, :string

      validate :season_or_meeting

      # The single season of the run (the meeting's when only a meeting is given), nil when the run spans several
      # seasons. (Defined on the class: the attribute reader of the param, in a module included after this one, would
      # hide a method of this module.)
      def season_id
        ids = requested_season_ids
        ids.one? ? ids.first : nil
      end
    end

    class_methods do
      # The finding's season and meeting.
      def params_from_finding(finding)
        { 'season_id' => finding.season_id, 'meeting_id' => payload_of(finding)['meeting_id'] }.compact
      end
    end

    # Every season of the scope (their health group is checked again after an apply).
    def health_season_ids = requested_season_ids

    def subject
      return ['meeting', meeting_id] if meeting_id.present?

      ids = requested_season_ids
      ids.one? ? ['season', ids.first] : nil
    end

    def label
      return scope_text('label_meeting', id: meeting_id) if meeting_id.present?

      ids = requested_season_ids
      ids.one? ? scope_text('label_season', id: ids.first) : scope_text('label_seasons', ids: ids.join(', '))
    end

    private

    # The season_id param itself (#season_id is derived from the whole scope).
    def season_param = attributes['season_id']

    # The ids of the season list (an empty Array for a blank or malformed list).
    def season_list_ids
      text = attributes['season_list'].to_s
      return [] unless SEASON_LIST_FORMAT.match?(text)

      text.scan(/\d+/).map(&:to_i)
    end

    # The seasons asked for, by id: season_id and the season list, else the meeting's season.
    def requested_season_ids
      ids = ([season_param] + season_list_ids).compact.map(&:to_i).uniq.sort
      ids.empty? && meeting ? [meeting.season_id] : ids
    end

    # "meeting_<id>", "season_<id>" or "seasons_<id>_<id>..." (the end of the script name).
    def scope_suffix
      return "meeting_#{meeting_id}" if meeting_id.present?

      ids = requested_season_ids
      ids.one? ? "season_#{ids.first}" : "seasons_#{ids.join('_')}"
    end

    def season_or_meeting
      error = scope_param_error
      errors.add(:base, error) if error
    end

    # The error text of params naming no target, a malformed season list or a season list with a meeting.
    def scope_param_error
      list = attributes['season_list'].to_s
      return scope_text('errors.no_target') if meeting_id.blank? && season_param.blank? && list.blank?
      return if list.blank?
      return I18n.t('maintenance.errors.season_list') unless SEASON_LIST_FORMAT.match?(list)

      I18n.t('maintenance.errors.season_list_with_meeting') if meeting_id.present?
    end

    # The seasons of the scope (only those found), by id.
    def seasons
      @seasons ||= GogglesDb::Season.where(id: requested_season_ids).order(:id).to_a
    end

    def meeting
      return @meeting if defined?(@meeting)

      @meeting = meeting_id.present? ? GogglesDb::Meeting.unscoped.find_by(id: meeting_id) : nil
    end

    # The error text of a meeting or season not found, or of a meeting of another season; nil when the scope is fine.
    def lookup_error
      return I18n.t('maintenance.errors.not_found', what: 'Meeting', id: meeting_id) if meeting_id.present? && meeting.nil?

      missing = requested_season_ids - seasons.map(&:id)
      return I18n.t('maintenance.errors.not_found', what: 'Season', id: missing.join(', ')) if missing.any?

      other_season_error
    end

    # The error text of a meeting outside the season given with it.
    def other_season_error
      season = seasons.first
      return if meeting.nil? || meeting.season_id == season.id

      scope_text('errors.other_season', id: meeting.id, season_id: season.id)
    end

    # The meetings to scan: the meeting, else every meeting of the seasons (call after #lookup_error).
    def scope_meetings = meeting ? [meeting] : GogglesDb::Meeting.unscoped.where(season_id: seasons.map(&:id))

    # The scope facts of the summary: 'season_id' and 'season' for one season ('season_ids', "<id>, <id>", for several)
    # and, for one meeting, 'meeting_id' and 'meeting'.
    def scope_facts
      facts = if seasons.one?
                { 'season_id' => seasons.first.id, 'season' => seasons.first.description }
              else
                { 'season_ids' => seasons.map(&:id).join(', ') }
              end
      meeting ? facts.merge('meeting_id' => meeting.id, 'meeting' => meeting.description.to_s.squish) : facts
    end

    # The plan subjects: the meeting, else every season (call after #lookup_error).
    def scope_subjects
      return [{ 'type' => 'meeting', 'id' => meeting.id }] if meeting

      seasons.map { |season| { 'type' => 'season', 'id' => season.id } }
    end

    # The first words of the console: "Season <id> <description>" or "Seasons <id>, <id>".
    def scope_title
      return "Season #{seasons.first.id} #{seasons.first.description.to_s.squish}" if seasons.one?

      "Seasons #{seasons.map(&:id).join(', ')}"
    end

    # "season_id=<id>[,<id>...], meeting_id=<id>|-" (the scope in the SQL header comment).
    def scope_sql_text = "season_id=#{seasons.map(&:id).join(',')}, meeting_id=#{meeting&.id || '-'}"

    def scope_text(key, **options) = I18n.t("maintenance.operations.#{self.class.i18n_key}.#{key}", **options)
  end
end
