# frozen_string_literal: true

module Merge
  # = Merge::DuplicateResultCleaner
  #
  #   - version:  7-0.7.25
  #   - author:   Steve A.
  #   - build:    20260201
  #
  # Detects and removes duplicate swimmer results within a meeting or across all meetings in a season.
  #
  # This strategy handles duplicates that may remain after badge merges or data imports,
  # where multiple MIRs/MRSs exist for the same swimmer in the same program.
  #
  # == Detection Rules:
  # - **Duplicate MIRs**: Same swimmer_id + meeting_program_id + matching timing
  # - **Duplicate Laps**: Same swimmer_id + meeting_individual_result_id + length_in_meters
  # - **Duplicate MRSs**: Same swimmer_id + meeting_relay_result_id
  # - **Duplicate RelayLaps**: Same swimmer_id + meeting_relay_swimmer_id + length_in_meters
  # - **Duplicate MRRs**: Same team_id + meeting_program_id + same (non-zero) final time, with equal swimmer sets
  #   or one side without swimmers; same time but different swimmer sets, or no swimmers on any relay of the
  #   group, are reported and never deleted
  #   (see RelayDuplicates)
  #
  # == Deletion Rules (when autofix=true):
  # - Keep the row with the lowest ID (oldest)
  # - If one row links to a non-existing badge, prefer deleting that one (after timing verification)
  # - Delete associated laps/relay_laps first (FK constraint); a removed relay result goes with its
  #   relay_laps and relay swimmers (relay_laps => meeting_relay_swimmers => meeting_relay_results)
  # - Relays: keep the one with swimmers (most first), then the lowest ID
  #
  # == Usage:
  #   cleaner = Merge::DuplicateResultCleaner.new(meeting: meeting, autofix: true)
  #   cleaner.display_report  # Preview duplicates found
  #   cleaner.prepare         # Generate SQL statements
  #   cleaner.single_transaction_sql_log  # Get wrapped SQL
  #
  class DuplicateResultCleaner # rubocop:disable Metrics/ClassLength
    attr_reader :meeting, :season, :autofix, :sql_log, :duplicates_report

    # == Params:
    # - <tt>:meeting</tt> => Meeting instance (optional, but one of meeting or season required)
    # - <tt>:season</tt> => Season instance (optional, processes all meetings in season)
    # - <tt>:autofix</tt> => when true, generates DELETE statements (default: false)
    #
    def initialize(meeting: nil, season: nil, autofix: false)
      raise(ArgumentError, 'Either meeting or season must be provided!') if meeting.nil? && season.nil?
      raise(ArgumentError, 'meeting must be a Meeting!') if meeting.present? && !meeting.is_a?(GogglesDb::Meeting)
      raise(ArgumentError, 'season must be a Season!') if season.present? && !season.is_a?(GogglesDb::Season)

      @meeting = meeting
      @season = season || meeting&.season
      @autofix = autofix
      @sql_log = []
      @duplicates_report = {}
    end
    #-- -----------------------------------------------------------------------
    #++

    # Returns the list of meetings to process.
    def meetings_to_process
      @meetings_to_process ||= if @meeting.present?
                                 [@meeting]
                               else
                                 GogglesDb::Meeting.where(season_id: @season.id).order(:id)
                               end
    end

    # Finds duplicate MIRs for a specific meeting.
    # Returns an array of hashes with swimmer info and duplicate MIR details.
    def find_duplicate_mirs(meeting_id)
      # Find swimmers with > 1 MIR in the same MeetingProgram
      swimmer_ids = GogglesDb::MeetingIndividualResult
                    .joins(meeting_program: { meeting_event: { meeting_session: :meeting } })
                    .where(meetings: { id: meeting_id })
                    .group(:swimmer_id, 'meeting_programs.id')
                    .having('COUNT(meeting_individual_results.id) > 1')
                    .pluck(:swimmer_id)
                    .uniq

      return [] if swimmer_ids.empty?

      # Get detailed info for each duplicate group
      duplicates = []
      swimmer_ids.each do |swimmer_id|
        swimmer = GogglesDb::Swimmer.find_by(id: swimmer_id)
        next unless swimmer

        mirs = GogglesDb::MeetingIndividualResult
               .joins(meeting_program: { meeting_event: { meeting_session: :meeting } })
               .includes(:team, :badge, :meeting_event)
               .where(meetings: { id: meeting_id }, swimmer_id: swimmer_id)
               .order('meeting_programs.id', :id)

        # Group by meeting_program_id to find actual duplicates
        mirs.group_by(&:meeting_program_id).each do |mprg_id, mir_group|
          next if mir_group.size <= 1

          duplicates << {
            swimmer: swimmer,
            meeting_program_id: mprg_id,
            mirs: mir_group,
            timing_match: mir_group.map { |mir| mir.to_timing.to_hundredths }.uniq.size == 1
          }
        end
      end
      duplicates
    end

    # Finds duplicate laps for a specific meeting.
    def find_duplicate_laps(meeting_id)
      GogglesDb::Lap
        .joins(meeting_individual_result: { meeting_program: { meeting_event: { meeting_session: :meeting } } })
        .where(meetings: { id: meeting_id })
        .group(:swimmer_id, :meeting_individual_result_id, :length_in_meters)
        .having('COUNT(laps.id) > 1')
        .count
        .keys
    end

    # Finds duplicate MRSs for a specific meeting.
    def find_duplicate_mrss(meeting_id)
      GogglesDb::MeetingRelaySwimmer
        .joins(meeting_relay_result: { meeting_program: { meeting_event: { meeting_session: :meeting } } })
        .where(meetings: { id: meeting_id })
        .group(:swimmer_id, :meeting_relay_result_id)
        .having('COUNT(meeting_relay_swimmers.id) > 1')
        .count
        .keys
    end

    # Finds duplicate relay_laps for a specific meeting.
    def find_duplicate_relay_laps(meeting_id)
      GogglesDb::RelayLap
        .joins(meeting_relay_result: { meeting_program: { meeting_event: { meeting_session: :meeting } } })
        .where(meetings: { id: meeting_id })
        .group(:swimmer_id, :meeting_relay_swimmer_id, :length_in_meters)
        .having('COUNT(relay_laps.id) > 1')
        .count
        .keys
    end

    # Finds duplicate MRRs (same program + team + final time, with equal swimmer sets or one side without
    # swimmers) for a specific meeting. Returns an array of <tt>[dup_id, keep_id]</tt> pairs.
    # See RelayDuplicates for the rules.
    def find_duplicate_mrrs(meeting_id)
      RelayDuplicates.new(meeting_id).pairs
    end

    # Finds the relay groups of the same team, program and time where no relay has swimmers: copies cannot be told
    # from distinct tied relays, so they are never deleted, only reported. Same hash shape as #find_ambiguous_mrrs.
    def find_unverifiable_mrrs(meeting_id)
      RelayDuplicates.new(meeting_id).undecided
    end

    # Finds the relay groups that share program + team + final time but have different non-empty swimmer sets
    # (two real relays that tied): never deleted, only reported. Returns an array of hashes
    # (<tt>:meeting_program_id, :team_id, :time, :mrr_ids</tt>).
    def find_ambiguous_mrrs(meeting_id)
      RelayDuplicates.new(meeting_id).ambiguous
    end
    #-- -----------------------------------------------------------------------
    #++

    # Displays a report of all duplicates found.
    # rubocop:disable-next Rails/Output, Metrics/MethodLength
    def display_report
      puts "\r\n#{'=' * 60}"
      puts 'Duplicate Result Cleaner Report'
      puts "Season: #{@season.id} - #{@season.description}" if @season
      puts "Meeting: #{@meeting.id} - #{@meeting.description}" if @meeting
      puts "Autofix: #{@autofix ? 'ENABLED' : 'disabled'}"
      puts "#{'=' * 60}\r\n"

      total_dup_mirs = 0
      total_dup_laps = 0
      total_dup_mrss = 0
      total_dup_relay_laps = 0
      total_dup_mrrs = 0
      total_tied_mrrs = 0
      total_blind_mrrs = 0

      meetings_to_process.each do |mtg|
        dup_mirs = find_duplicate_mirs(mtg.id)
        dup_laps = find_duplicate_laps(mtg.id)
        dup_mrss = find_duplicate_mrss(mtg.id)
        dup_relay_laps = find_duplicate_relay_laps(mtg.id)
        dup_mrrs = find_duplicate_mrrs(mtg.id)
        relays = RelayDuplicates.new(mtg.id)

        next if dup_mirs.empty? && dup_laps.empty? && dup_mrss.empty? &&
                dup_relay_laps.empty? && dup_mrrs.empty? && relays.ambiguous.empty? && relays.undecided.empty?

        puts "\r\n--- Meeting #{mtg.id}: #{mtg.description} ---"

        if dup_mirs.any?
          puts "\r\nDuplicate MIRs found: #{dup_mirs.size} groups"
          dup_mirs.each do |dup|
            puts "  Swimmer #{dup[:swimmer].id}: #{dup[:swimmer].complete_name} (#{dup[:swimmer].year_of_birth})"
            puts "    Program ID: #{dup[:meeting_program_id]}, Timing match: #{dup[:timing_match]}"
            dup[:mirs].each do |mir|
              badge_exists = GogglesDb::Badge.exists?(id: mir.badge_id)
              badge_status = badge_exists ? '' : ' [BADGE MISSING!]'
              short_label = mir.badge&.decorate&.short_label
              puts "    - MIR #{mir.id}: #{mir.to_timing} => team #{mir.team_id} " \
                   "(#{mir.team&.editable_name}), badge #{mir.badge_id}#{badge_status} #{short_label}"
            end
          end
          total_dup_mirs += dup_mirs.size
        end

        puts "  Duplicate laps: #{dup_laps.size} groups" if dup_laps.any?
        puts "  Duplicate MRSs: #{dup_mrss.size} groups" if dup_mrss.any?
        puts "  Duplicate relay_laps: #{dup_relay_laps.size} groups" if dup_relay_laps.any?
        puts "  Duplicate MRRs: #{dup_mrrs.size} pairs" if dup_mrrs.any?
        print_unresolved_relays(relays.ambiguous, relays.undecided)

        total_dup_laps += dup_laps.size
        total_dup_mrss += dup_mrss.size
        total_dup_relay_laps += dup_relay_laps.size
        total_dup_mrrs += dup_mrrs.size
        total_tied_mrrs += relays.ambiguous.size
        total_blind_mrrs += relays.undecided.size

        @duplicates_report[mtg.id] = {
          mirs: dup_mirs, laps: dup_laps, mrss: dup_mrss,
          relay_laps: dup_relay_laps, mrrs: dup_mrrs, mrrs_tied: relays.ambiguous, mrrs_no_swimmers: relays.undecided
        }
      end

      puts "\r\n#{'=' * 60}"
      puts 'TOTALS:'
      puts "  Duplicate MIR groups: #{total_dup_mirs}"
      puts "  Duplicate lap groups: #{total_dup_laps}"
      puts "  Duplicate MRS groups: #{total_dup_mrss}"
      puts "  Duplicate relay_lap groups: #{total_dup_relay_laps}"
      puts "  Duplicate MRR pairs: #{total_dup_mrrs}"
      puts "  Same team and time, different swimmers (not deleted): #{total_tied_mrrs}" if total_tied_mrrs.positive?
      puts "  Same team and time, no swimmers (not deleted): #{total_blind_mrrs}" if total_blind_mrrs.positive?
      puts "#{'=' * 60}\r\n"
    end
    #-- -----------------------------------------------------------------------
    #++

    # Prepares the SQL script for duplicate deletions.
    # Only generates statements when @autofix is true.
    def prepare
      return unless @autofix

      @sql_log = []
      add_script_header

      meetings_to_process.each do |mtg|
        prepare_deletions_for_meeting(mtg)
      end

      @sql_log
    end

    # Returns the SQL log wrapped in a transaction.
    def single_transaction_sql_log
      return [] if @sql_log.empty?

      wrapped = []
      wrapped << '-- SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";'
      wrapped << 'SET AUTOCOMMIT = 0;'
      wrapped << 'START TRANSACTION;'
      wrapped << ''
      wrapped.concat(@sql_log)
      wrapped << ''
      wrapped << '-- --------------------------------------------------------------------------'
      wrapped << ''
      wrapped << 'COMMIT;'
      wrapped
    end

    private

    # Prints the relay groups that are reported but never deleted.
    def print_unresolved_relays(tied_mrrs, blind_mrrs)
      [[tied_mrrs, 'Same team and time, different swimmers (NOT duplicates, left as they are)'],
       [blind_mrrs, 'Same team and time, no swimmers: cannot tell copies from tied relays (not deleted)']].each do |groups, label|
        next if groups.empty?

        $stdout.puts "  #{label}: #{groups.size} groups"
        groups.each do |grp|
          $stdout.puts "    Program #{grp[:meeting_program_id]}, team #{grp[:team_id]}, #{grp[:time]}: MRRs #{grp[:mrr_ids].join(', ')}"
        end
      end
    end

    def add_script_header
      @sql_log << "-- Duplicate Result Cleaner - Generated #{Time.zone.now}"
      @sql_log << "-- Season: #{@season.id}" if @season
      @sql_log << "-- Meeting: #{@meeting.id}" if @meeting
      @sql_log << ''
    end

    # Generates deletion SQL for a specific meeting.
    def prepare_deletions_for_meeting(mtg)
      dup_mirs = find_duplicate_mirs(mtg.id)
      dup_laps = find_duplicate_laps(mtg.id)
      dup_mrss = find_duplicate_mrss(mtg.id)
      dup_relay_laps = find_duplicate_relay_laps(mtg.id)
      relays = RelayDuplicates.new(mtg.id)

      # Nothing to delete: no section (the relay groups that are only reported stay in the report)
      return if dup_mirs.empty? && dup_laps.empty? && dup_mrss.empty? && dup_relay_laps.empty? && relays.empty?

      @sql_log << "-- Meeting #{mtg.id}: #{mtg.description}"
      @sql_log << ''

      # Step 1: Delete duplicate laps (FK constraint - must delete before MIRs)
      prepare_lap_deletions(mtg.id)

      # Step 2: Delete duplicate MIRs
      prepare_mir_deletions(mtg.id, dup_mirs)

      # Step 3: Delete duplicate relay_laps
      prepare_relay_lap_deletions(mtg.id)

      # Step 4: Delete duplicate MRSs and duplicate MRRs, in FK order (relay_laps => MRSs => MRRs),
      # with the relay swimmer counters recomputed
      @sql_log.concat(relays.sql_lines)

      @sql_log << ''
    end

    def prepare_lap_deletions(meeting_id)
      @sql_log << '-- Delete duplicate laps (same swimmer + MIR + length_in_meters, keep lowest ID)'
      @sql_log << <<~SQL.squish
        DELETE l1
        FROM laps l1
        INNER JOIN meeting_individual_results mir ON l1.meeting_individual_result_id = mir.id
        INNER JOIN meeting_programs mp ON mir.meeting_program_id = mp.id
        INNER JOIN meeting_events me ON mp.meeting_event_id = me.id
        INNER JOIN meeting_sessions ms ON me.meeting_session_id = ms.id
        INNER JOIN laps l2 ON
          l1.meeting_individual_result_id = l2.meeting_individual_result_id
          AND l1.swimmer_id = l2.swimmer_id
          AND l1.length_in_meters = l2.length_in_meters
          AND l1.id > l2.id
        WHERE ms.meeting_id = #{meeting_id};
      SQL
      @sql_log << ''
    end

    def prepare_mir_deletions(_meeting_id, dup_mirs)
      return if dup_mirs.empty?

      @sql_log << '-- Delete duplicate MIRs'

      dup_mirs.each do |dup|
        # Prefer deleting MIRs with missing badges, otherwise delete higher IDs
        mirs_to_delete = dup[:mirs].sort_by do |mir|
          badge_exists = GogglesDb::Badge.exists?(id: mir.badge_id)
          # Sort: missing badge first (0), then by ID descending
          [badge_exists ? 1 : 0, -mir.id]
        end

        # Keep the last one (lowest ID with existing badge), delete the rest
        keep_mir = mirs_to_delete.pop
        mirs_to_delete.each do |mir|
          # First delete associated laps
          @sql_log << "DELETE FROM laps WHERE meeting_individual_result_id = #{mir.id};"
          @sql_log << "DELETE FROM meeting_individual_results WHERE id = #{mir.id}; -- keeping #{keep_mir.id}"
        end
      end
      @sql_log << ''
    end

    def prepare_relay_lap_deletions(meeting_id)
      @sql_log << '-- Delete duplicate relay_laps (same swimmer + MRS + length_in_meters, keep lowest ID)'
      @sql_log << <<~SQL.squish
        DELETE rl1
        FROM relay_laps rl1
        INNER JOIN meeting_relay_swimmers mrs ON rl1.meeting_relay_swimmer_id = mrs.id
        INNER JOIN meeting_relay_results mrr ON mrs.meeting_relay_result_id = mrr.id
        INNER JOIN meeting_programs mp ON mrr.meeting_program_id = mp.id
        INNER JOIN meeting_events me ON mp.meeting_event_id = me.id
        INNER JOIN meeting_sessions ms ON me.meeting_session_id = ms.id
        INNER JOIN relay_laps rl2 ON
          rl1.meeting_relay_swimmer_id = rl2.meeting_relay_swimmer_id
          AND rl1.swimmer_id = rl2.swimmer_id
          AND rl1.length_in_meters = rl2.length_in_meters
          AND rl1.id > rl2.id
        WHERE ms.meeting_id = #{meeting_id};
      SQL
      @sql_log << ''
    end
  end
end
