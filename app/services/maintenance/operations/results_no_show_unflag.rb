# frozen_string_literal: true

module Maintenance
  module Operations
    #
    # = Maintenance::Operations::ResultsNoShowUnflag ('results.no_show_unflag')
    #
    # One-off repair of the no-shows stored by the older imports as disqualified: a swimmer (or a relay) entered but
    # absent is now stored with disqualified = false, rank 0, no time and the printed marker ("NP", "Assente", ...)
    # kept in disqualification_notes. Clears the flag on the rows stored before that change, individual and relay
    # results, in a season or in one meeting, with Fix::StoredNoShows (which rows, what the UPDATEs write and why they
    # are safe to replay: see its class comment) wrapped in one transaction.
    #
    # The dry run lists the counts per meeting and per note, and the rows left flagged per reason (a no-show note on a
    # row with a disqualification code, retired, other notes, no note); a no-show note with a code is also a warning.
    #
    # Params: season_id and/or meeting_id (at least one; with both, the meeting must belong to the season). Checkbox
    # confirmation. No health check offers it (no Fix button): it is opened from /operations. Suggests 'ranks.recompute'
    # on the same scope when a row had a rank (never chained). The console lists the counts per meeting.
    #
    class ResultsNoShowUnflag < Maintenance::Operation
      self.key = 'results.no_show_unflag'
      self.confirmation = :confirm
      self.outbox_kind = 'fix'
      self.health_group = 'results'
      self.fixes = [].freeze

      MAX_LISTED = 200

      param :season_id, :integer, lookup: :season
      param :meeting_id, :integer, lookup: :meeting

      validate :one_target

      # The Fix::StoredNoShows of the last plan.
      attr_reader :scan

      def self.params_from_finding(finding)
        { 'season_id' => finding.season_id, 'meeting_id' => payload_of(finding)['meeting_id'] }.compact
      end

      def file_base = meeting_id.present? ? "fix_no_shows-meeting_#{meeting_id}" : "fix_no_shows-season_#{season_param}"

      # (the season param, else the meeting's season)
      def season_id = season_param.presence || meeting&.season_id

      def subject = meeting_id.present? ? ['meeting', meeting_id] : ['season', season_param]

      def label
        return I18n.t('maintenance.operations.results_no_show_unflag.label_meeting', id: meeting_id) if meeting_id.present?

        I18n.t('maintenance.operations.results_no_show_unflag.label_season', id: season_param)
      end

      # 'ranks.recompute' on the same scope when a row to unflag had a rank (never chained).
      def follow_ups(plan)
        return [] if plan.blocked? || plan.empty? || plan.summary['ranks_reset'].to_i.zero?

        params = meeting_id.present? ? { 'meeting_id' => meeting_id } : { 'season_id' => season_param }
        [{ 'operation_key' => 'ranks.recompute', 'params' => params }]
      end

      protected

      def build_plan
        error = lookup_error
        return blank_plan(errors: [error]) if error

        @scan = Fix::StoredNoShows.new(meetings: meeting ? [meeting] : GogglesDb::Meeting.unscoped.where(season_id: season.id)).call
        print_report
        blank_plan(subjects: [{ 'type' => subject.first, 'id' => subject.second }], summary: summary_facts, warnings: warning_texts,
                   sql_lines: wrap(scan.statements))
      end

      private

      def season_param = attributes['season_id']

      def one_target
        errors.add(:base, I18n.t('maintenance.operations.results_no_show_unflag.errors.no_target')) if meeting_id.blank? && season_param.blank?
      end

      def season
        return @season if defined?(@season)

        @season = (id = season_param.presence || meeting&.season_id) && GogglesDb::Season.find_by(id:)
      end

      def meeting
        return @meeting if defined?(@meeting)

        @meeting = meeting_id.present? ? GogglesDb::Meeting.unscoped.find_by(id: meeting_id) : nil
      end

      def lookup_error
        return I18n.t('maintenance.errors.not_found', what: 'Meeting', id: meeting_id) if meeting_id.present? && meeting.nil?
        return I18n.t('maintenance.errors.not_found', what: 'Season', id: season_param) if season.nil?
        return if meeting.nil? || meeting.season_id == season.id

        I18n.t('maintenance.operations.results_no_show_unflag.errors.other_season', id: meeting.id, season_id: season.id)
      end

      # { 'individual' => n, 'relay' => m } of +rows+ (both keys always present).
      def per_table(rows) = Fix::StoredNoShows::TABLES.keys.index_with { |table| rows.count { |row| row.table == table } }

      # { note => { 'individual' => n, 'relay' => m } }, notes sorted.
      def per_note(rows)
        rows.group_by(&:note).sort_by { |note, _list| note.to_s }.to_h { |note, list| [note.to_s, per_table(list)] }
      end

      # [[meeting_id, rows], ...] of the rows to unflag, by meeting id.
      def by_meeting = scan.to_unflag.group_by(&:meeting_id).sort

      def summary_facts
        totals = per_table(scan.to_unflag)
        scope_facts.merge(
          'meetings' => by_meeting.size, 'individual_no_shows' => totals['individual'], 'relay_no_shows' => totals['relay'],
          'ranks_reset' => scan.to_unflag.count { |row| row.rank.to_i != 0 }, 'by_note' => per_note(scan.to_unflag),
          'by_meeting' => by_meeting_facts, 'left_flagged' => left_flagged_facts
        )
      end

      def scope_facts
        facts = { 'season_id' => season.id, 'season' => season.description }
        meeting ? facts.merge('meeting_id' => meeting.id, 'meeting' => scan.meeting_text(meeting.id)) : facts
      end

      # The counts per meeting (capped).
      def by_meeting_facts
        by_meeting.first(MAX_LISTED).map { |id, list| { 'meeting_id' => id, 'meeting' => scan.meeting_text(id) }.merge(per_table(list)) }
      end

      # Per reason: the counts per table and, but for the empty notes, per note (capped).
      def left_flagged_facts
        scan.left_flagged.to_h do |reason, list|
          facts = per_table(list)
          facts['by_note'] = per_note(list).first(MAX_LISTED).to_h unless reason == 'no_note' || list.empty?
          [reason, facts]
        end
      end

      def warning_texts
        count = scan.left_flagged['has_code'].size
        count.positive? ? [I18n.t('maintenance.operations.results_no_show_unflag.warnings.has_code', count:)] : []
      end

      # "<n> individual, <m> relay" of +rows+.
      def counts_text(rows)
        counts = per_table(rows)
        "#{counts['individual']} individual, #{counts['relay']} relay"
      end

      # The console: one line per meeting with rows to unflag, then the rows left flagged per reason.
      def print_report
        $stdout.puts("Season #{season.id} #{season.description.to_s.squish}: #{scan.to_unflag.size} no-shows to unflag")
        by_meeting.each { |id, list| $stdout.puts("- Meeting #{id} '#{scan.meeting_text(id)}': #{counts_text(list)}") }
        scan.left_flagged.each { |reason, list| $stdout.puts("Left flagged (#{reason}): #{counts_text(list)}") if list.any? }
      end

      # Same wrapper as MeetingSetCancelled (one transaction).
      def wrap(statements)
        return [] if statements.empty?

        [
          "-- Data health, unflag no-shows: season_id=#{season.id}, meeting_id=#{meeting&.id || '-'}; #{counts_text(scan.to_unflag)} results\r\n",
          'SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";', 'SET AUTOCOMMIT = 0;', 'START TRANSACTION;', "--\r\n",
          *statements, "\r\n--\r\n", 'COMMIT;'
        ]
      end
    end
  end
end
