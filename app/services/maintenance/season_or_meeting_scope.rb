# frozen_string_literal: true

module Maintenance
  #
  # = Maintenance::SeasonOrMeetingScope
  #
  # The scope of an operation that works on a whole season or on one meeting of it (included by
  # Maintenance::Operations::ResultsNoShowUnflag and Maintenance::Operations::ProgramsSweep): the params season_id and
  # meeting_id (at least one; with both, the meeting must belong to the season), their lookups and errors, and what
  # follows from the scope: #season_id, #subject, #label, the meetings to scan and the scope facts of the summary.
  #
  # The including operation declares no other param before these two (form order: season, meeting) and provides the
  # texts 'maintenance.operations.<i18n_key>.label_season', '.label_meeting' and '.errors.{no_target,other_season}'.
  #
  module SeasonOrMeetingScope
    extend ActiveSupport::Concern

    included do
      param :season_id, :integer, lookup: :season
      param :meeting_id, :integer, lookup: :meeting

      validate :season_or_meeting

      # (the season param, else the meeting's season; defined on the class: the attribute reader of the param, in a
      # module included after this one, would hide a method of this module)
      def season_id = season_param.presence || meeting&.season_id
    end

    class_methods do
      # The finding's season and meeting.
      def params_from_finding(finding)
        { 'season_id' => finding.season_id, 'meeting_id' => payload_of(finding)['meeting_id'] }.compact
      end
    end

    def subject = meeting_id.present? ? ['meeting', meeting_id] : ['season', season_param]

    def label
      return scope_text('label_meeting', id: meeting_id) if meeting_id.present?

      scope_text('label_season', id: season_param)
    end

    private

    # The season_id param itself (#season_id falls back to the meeting's season).
    def season_param = attributes['season_id']

    # "meeting_<id>" or "season_<id>" (the end of the script name).
    def scope_suffix = meeting_id.present? ? "meeting_#{meeting_id}" : "season_#{season_param}"

    def season_or_meeting
      errors.add(:base, scope_text('errors.no_target')) if meeting_id.blank? && season_param.blank?
    end

    def season
      return @season if defined?(@season)

      @season = (id = season_param.presence || meeting&.season_id) && GogglesDb::Season.find_by(id:)
    end

    def meeting
      return @meeting if defined?(@meeting)

      @meeting = meeting_id.present? ? GogglesDb::Meeting.unscoped.find_by(id: meeting_id) : nil
    end

    # The error text of a meeting or season not found, or of a meeting of another season; nil when both are fine.
    def lookup_error
      return I18n.t('maintenance.errors.not_found', what: 'Meeting', id: meeting_id) if meeting_id.present? && meeting.nil?
      return I18n.t('maintenance.errors.not_found', what: 'Season', id: season_param) if season.nil?
      return if meeting.nil? || meeting.season_id == season.id

      scope_text('errors.other_season', id: meeting.id, season_id: season.id)
    end

    # The meetings to scan: the meeting, else every meeting of the season (call after #lookup_error).
    def scope_meetings = meeting ? [meeting] : GogglesDb::Meeting.unscoped.where(season_id: season.id)

    # The scope facts of the summary: 'season_id', 'season' and, for one meeting, 'meeting_id', 'meeting'.
    def scope_facts
      facts = { 'season_id' => season.id, 'season' => season.description }
      meeting ? facts.merge('meeting_id' => meeting.id, 'meeting' => meeting.description.to_s.squish) : facts
    end

    def scope_text(key, **options) = I18n.t("maintenance.operations.#{self.class.i18n_key}.#{key}", **options)
  end
end
