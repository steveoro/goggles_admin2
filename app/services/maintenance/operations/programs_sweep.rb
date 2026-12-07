# frozen_string_literal: true

module Maintenance
  module Operations
    #
    # = Maintenance::Operations::ProgramsSweep ('programs.sweep')
    #
    # Deletes the empty meeting programs of a season or of one meeting, with Fix::EmptyPrograms (which programs, which
    # ones it keeps and why its DELETEs are safe to replay: see its class comment) wrapped in one transaction. Fixes the
    # 'results.empty_programs' finding: the Fix button of a finding sweeps its meeting, the button on the check's page
    # the whole season (.season_wide?); opened from /operations, the form lists every season holding empty programs
    # (.form_defaults). The results group of each season is checked again after an apply.
    #
    # The dry run lists the programs to delete per season and per meeting (event, category, gender) and the empty
    # programs kept per reason; a program kept for its laps is also a warning.
    #
    # Params: season_id, meeting_id and season_list (Maintenance::SeasonOrMeetingScope). Checkbox confirmation. Bumps the
    # Data-Fix DB generation (a review in progress may have matched a program).
    #
    class ProgramsSweep < Maintenance::Operation
      include Maintenance::SeasonOrMeetingScope

      self.key = 'programs.sweep'
      self.confirmation = :confirm
      self.outbox_kind = 'purge'
      self.health_group = 'results'
      self.fixes = %w[results.empty_programs].freeze
      self.bumps_db_generation = true

      MAX_LISTED = 200

      # The Fix::EmptyPrograms of the last plan.
      attr_reader :scan

      # Also offered on the check's page, for the whole season.
      def self.season_wide? = true

      # The seasons holding empty programs, as the season list (none: an empty form).
      def self.form_defaults
        ids = Fix::EmptyPrograms.season_ids
        ids.any? ? { 'season_list' => ids.join(', ') } : {}
      end

      def file_base = "purge_empty_programs-#{scope_suffix}"

      protected

      def build_plan
        error = lookup_error
        return blank_plan(errors: [error]) if error

        @scan = Fix::EmptyPrograms.new(meetings: scope_meetings).call
        print_report
        blank_plan(subjects: scope_subjects, summary: summary_facts, warnings: warning_texts,
                   sql_lines: wrap(scan.statements))
      end

      private

      # [[meeting_id, rows], ...] of the programs to delete, by meeting id.
      def by_meeting = scan.to_delete.group_by(&:meeting_id).sort

      def summary_facts
        scope_facts.merge(
          'meetings' => by_meeting.size, 'empty_programs' => scan.to_delete.size, 'programs_by_season' => by_season,
          'programs_by_meeting' => by_meeting.first(MAX_LISTED).map { |id, list| meeting_facts(id, list) },
          'programs_kept' => scan.kept.transform_values(&:size), 'programs_kept_list' => kept_list
        )
      end

      # { season id (String) => programs to delete } for every season of the scope.
      def by_season
        counts = scan.to_delete.map { |row| scan.meetings_by_id[row.meeting_id].season_id }.tally
        seasons.to_h { |season| [season.id.to_s, counts.fetch(season.id, 0)] }
      end

      def meeting_facts(meeting_id, rows)
        { 'meeting_id' => meeting_id, 'meeting' => scan.meeting_text(meeting_id), 'programs' => rows.size, 'items' => rows.map(&:text) }
      end

      # The programs kept, per reason with any (capped).
      def kept_list
        scan.kept.reject { |_reason, rows| rows.empty? }.transform_values do |rows|
          rows.first(MAX_LISTED).map { |row| { 'id' => row.id, 'meeting_id' => row.meeting_id, 'program' => row.text } }
        end
      end

      def warning_texts
        count = scan.kept['laps'].size
        count.positive? ? [I18n.t('maintenance.operations.programs_sweep.warnings.laps', count:)] : []
      end

      # The console: one line per meeting with programs to delete, then the programs kept per reason.
      def print_report
        $stdout.puts("#{scope_title}: #{scan.to_delete.size} empty programs to delete")
        by_meeting.each do |id, list|
          $stdout.puts("- Meeting #{id} '#{scan.meeting_text(id)}': #{list.size} (#{list.map(&:text).join(', ')})")
        end
        scan.kept.each { |reason, list| $stdout.puts("Kept (#{reason}): #{list.size}") if list.any? }
      end

      # Same wrapper as ResultsNoShowUnflag (one transaction).
      def wrap(statements)
        return [] if statements.empty?

        [
          "-- Data health, delete empty programs: #{scope_sql_text}; #{scan.to_delete.size} programs\r\n",
          'SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";', 'SET AUTOCOMMIT = 0;', 'START TRANSACTION;', "--\r\n",
          *statements, "\r\n--\r\n", 'COMMIT;'
        ]
      end
    end
  end
end
