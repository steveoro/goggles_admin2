# frozen_string_literal: true

module Maintenance
  module Operations
    #
    # = Maintenance::Operations::RanksRecompute ('ranks.recompute')
    #
    # Recomputes the MIR / MRR ranks of one meeting (or of a whole season) with Recompute::Ranks (the code of
    # 'recompute:ranks'; rule: Recompute::CompetitionRanking, equal times share a rank, rank 0 for a disqualified,
    # out-of-race or timeless result). Fixes the 'results.ranks' finding (the results group is checked again after an apply);
    # also offered as a follow-up button after a 'results.dedupe' or 'badge.merge' apply on the same meeting, never chained.
    # One click, except on a FINA or LEN season (Recompute::International): their ranks are the official places among
    # every nation, re-ranked only by hand, so the dry run shows a red warning (summary 'international') and the apply
    # asks for the typed text "RERANK <FINA|LEN> <target id>".
    # The console holds the progress lines of the rake task: one line per meeting, with its number of rank updates.
    # Summary: 'meetings' (every meeting listed), 'updates', 'updates_by_meeting' (only the meetings with updates, the
    # most updates first).
    #
    class RanksRecompute < Maintenance::Operation
      self.key = 'ranks.recompute'
      self.confirmation = :one_click
      self.outbox_kind = 'recompute'
      self.health_group = 'results'
      self.fixes = %w[results.ranks].freeze

      param :meeting_id
      param :season_id

      validate :one_target

      # The Recompute::Ranks of the last plan (read by the rake caller, phase 13).
      attr_reader :ranker

      def self.params_from_finding(finding)
        { 'meeting_id' => payload_of(finding)['meeting_id'] || finding.subject_id }
      end

      def file_base = season_param? ? "recompute_ranks-season_#{season_param}" : "recompute_ranks-meeting_#{meeting_id}"

      # (the season param, else the meeting's season)
      def season_id = season_param.presence || meeting&.season_id

      def subject = season_param? ? ['season', season_param] : ['meeting', meeting_id]

      # 'FINA' | 'LEN' for a target in a FINA/LEN season (Recompute::International: official places among every nation,
      # only the Italian swimmers imported), else nil.
      def federation_code
        return @federation_code if defined?(@federation_code)

        @federation_code = Recompute::International.federation_code(safe { season_id })
      end

      # A FINA/LEN target asks for the typed text (re-ranking there only by hand); one click otherwise.
      def confirmation_for(_plan) = federation_code ? :typed : self.class.confirmation

      def typed_token = federation_code ? "RERANK #{federation_code} #{subject.second}" : nil

      def label
        return I18n.t('maintenance.operations.ranks_recompute.label_season', id: season_param) if season_param?

        I18n.t('maintenance.operations.ranks_recompute.label_meeting', id: meeting_id)
      end

      protected

      def build_plan
        return blank_plan(errors: [not_found_error]) if season.nil? && meeting.nil?

        @ranker = ranker = Recompute::Ranks.new(season:, meeting:).call do |event, payload|
          $stdout.puts("- #{payload}") if event == :meeting
        end
        blank_plan(subjects: [{ 'type' => subject.first, 'id' => subject.second }],
                   summary: summary_of(ranker), warnings: international_warnings, sql_lines: ranker.sql_log)
      end

      private

      # { 'meeting id' => updates } of the meetings with rank updates only, the most updates first (then by id).
      # (a FINA/LEN target: 'international', the summary key the dry run page shows as a red warning)
      def summary_of(ranker)
        { 'season_id' => ranker.season.id, 'meetings' => ranker.meetings.size, 'updates' => ranker.updates_count,
          'updates_by_meeting' => changed_meetings(ranker) }.merge(federation_code ? { 'international' => federation_code } : {})
      end

      def international_warnings
        federation_code ? [I18n.t('maintenance.operations.ranks_recompute.warnings.international', federation: federation_code)] : []
      end

      def changed_meetings(ranker)
        ranker.updates_by_meeting.select { |_id, count| count.positive? }
              .sort_by { |id, count| [-count, id] }.to_h { |id, count| [id.to_s, count] }
      end

      # The season_id param itself (#season_id falls back to the meeting's season).
      def season_param = attributes['season_id']
      def season_param? = season_param.present?

      def one_target
        errors.add(:base, I18n.t('maintenance.operations.ranks_recompute.errors.no_target')) if meeting_id.blank? && !season_param?
      end

      # The same lookups as the rake task (season first).
      def season
        return @season if defined?(@season)

        @season = season_param? ? GogglesDb::Season.joins(:meetings).includes(:meetings).find_by(id: season_param) : nil
      end

      def meeting
        return @meeting if defined?(@meeting)

        @meeting = meeting_id.present? ? GogglesDb::Meeting.joins(:meeting_programs).includes(:meeting_programs).find_by(id: meeting_id) : nil
      end

      def not_found_error
        return I18n.t('maintenance.errors.not_found', what: 'Season', id: season_param) if season_param?

        I18n.t('maintenance.errors.not_found', what: 'Meeting', id: meeting_id)
      end
    end
  end
end
