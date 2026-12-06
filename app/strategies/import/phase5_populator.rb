# frozen_string_literal: true

module Import
  #
  # = Phase5Populator
  #
  # Populates temporary data_import_* tables from source result file.
  # Reads phases 1-4 JSON for entity IDs, generates import_keys using the legacy import-key patterns,
  # and inserts individual results + laps into GogglesDb data_import tables.
  #
  # Supports both LT2 and LT4 source formats through automatic normalization:
  # - LT2 (layoutType: 2): Sections/rows structure → normalized to LT4 via Layout2To4 adapter
  # - LT4 (layoutType: 4): Events array structure → used directly
  #
  # Format is auto-detected from the source file's 'layoutType' field. LT2 files are
  # automatically normalized to LT4 format during load, allowing a single code path for
  # all population logic.
  #
  # == Usage:
  #   populator = Import::Phase5Populator.new(
  #     source_path: '/path/to/source.json',
  #     phase1_path: '/path/to/phase1.json',
  #     phase2_path: '/path/to/phase2.json',
  #     phase3_path: '/path/to/phase3.json',
  #     phase4_path: '/path/to/phase4.json'
  #   )
  #   populator.populate!
  #
  # @author Steve A.
  #
  class Phase5Populator # rubocop:disable Metrics/ClassLength
    # Version of the rules binding the staged individual rows to the existing results ('_meta.populate.binding_version'):
    # 2 = the exact (swimmer, team) pass plus the second pass by swimmer (#bind_remaining_rows_by_swimmer!).
    # A Phase 5 staged with an older version is stale (DataFix::Pipeline#stale?: 'staging_rules').
    BINDING_VERSION = 2
    # Ambiguous bindings kept in the stats (all of them are counted).
    AMBIGUOUS_BINDINGS_LIMIT = 50
    # Events whose printed ranks are not ranks within category + gender (the PDF extraction marks them "ranks":
    # "heat" (positions in each heat) or "event" (positions across the whole event); their rows carry no 'ranking').
    # Only these events get computed ranks: every other source keeps its printed ranks.
    COMPUTED_RANK_SCOPES = %w[heat event].freeze
    # Timing values of a relay leg whose split is unknown (staged as NULL, not as 0'00.00).
    UNKNOWN_TIMING = { minutes: nil, seconds: nil, hundredths: nil }.freeze

    attr_reader :source_path, :phase1_path, :phase2_path, :phase3_path, :phase4_path, :phase5_output_path,
                :source_data, :phase1_data, :phase2_data, :phase3_data, :phase4_data,
                :stats, :data_integrator, :programs

    def initialize(source_path:, phase1_path:, phase2_path:, phase3_path:, phase4_path:, categories_cache: nil,
                   progress: Import::Progress.default)
      @source_path = source_path
      @progress = progress || Import::Progress::Null.new
      @categories_cache = categories_cache
      @phase1_path = phase1_path
      @phase2_path = phase2_path
      @phase3_path = phase3_path
      @phase4_path = phase4_path
      # Derive phase5 output path from phase4 path
      @phase5_output_path = phase4_path.gsub('phase4', 'phase5')
      @stats = {
        mir_created: 0,
        laps_created: 0,
        relay_results_created: 0,
        relay_swimmers_created: 0,
        relay_laps_created: 0,
        programs_matched: 0,
        mirs_matched: 0,
        ranks_computed: 0,
        errors: []
      }
      @stats[:collisions] = []
      reset_binding_stats!
      # Hash to collect program groups: program_key => program_data
      @programs = {}
      # Parity counters per program key: { 'expected' => source rows with a category, 'staged' => rows created }
      @parity = Hash.new { |hash, key| hash[key] = { 'expected' => 0, 'staged' => 0 } }
    end

    # Main entry point: load phase files, then truncate + populate the tables of this source in ONE transaction
    # (a failure leaves the previous staging rows in place); finally the parity check and the phase5 output.
    # Note: LT2 files are normalized to LT4 format during load_phase_files!
    #
    # Extra stats:
    # - collisions: [{ import_key:, other_source:, table: }] for keys already staged by ANOTHER source (the row is
    #   not reused any more: the phase 5 verdict is blocked until that source is committed);
    # - parity: { 'expected', 'staged', 'mismatched_programs' => ['<program key>: staged/expected', ...] }
    #   (source result rows with a category vs staged rows, per program);
    # - binding_version (BINDING_VERSION), cross_team_bindings (rows bound by the second pass, also counted in
    #   mirs_matched), ambiguous_bindings ([{ meeting_program_id:, swimmer_id:, import_keys:, mir_ids: }], first
    #   AMBIGUOUS_BINDINGS_LIMIT) and ambiguous_bindings_count: see #bind_remaining_rows_by_swimmer!;
    # - ranks_computed: staged rows ranked by #assign_computed_ranks! (events marked "ranks": "heat" | "event").
    def populate!
      @stats[:collisions] = []
      @parity = Hash.new { |hash, key| hash[key] = { 'expected' => 0, 'staged' => 0 } }
      load_phase_files!

      # All files are now in LT4 format (normalized if needed)
      Rails.logger.info('[Phase5Populator] Populating from LT4 format (normalized if LT2)')
      ActiveRecord::Base.transaction do
        truncate_tables!
        populate_lt4_results!
      end
      @stats[:parity] = parity_report
      write_phase5_output!
      stats
    end

    private

    # Clear existing data_import_* records for the current source file only
    # This allows working on multiple files simultaneously without data loss
    def truncate_tables!
      @created_import_records = {}
      GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path).delete_all
      GogglesDb::DataImportLap.where(phase_file_path: source_path).delete_all
      GogglesDb::DataImportMeetingRelayResult.where(phase_file_path: source_path).delete_all
      GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: source_path).delete_all
      GogglesDb::DataImportRelayLap.where(phase_file_path: source_path).delete_all
    end

    # Load all phase JSON files and normalize source to LT4 format
    def load_phase_files!
      @source_data = JSON.parse(File.read(source_path))

      # Detect format before loading other phases
      original_format = detect_source_format

      @phase1_data = JSON.parse(File.read(phase1_path)) if File.exist?(phase1_path)
      @phase2_data = JSON.parse(File.read(phase2_path)) if File.exist?(phase2_path)
      @phase3_data = JSON.parse(File.read(phase3_path)) if File.exist?(phase3_path)
      @phase4_data = JSON.parse(File.read(phase4_path)) if File.exist?(phase4_path)

      # Initialize data integrator for gender/category inference
      season = extract_season
      @data_integrator = Phase5::DataIntegrator.new(
        source_data: @source_data,
        phase3_data: @phase3_data,
        season: season,
        categories_cache: @categories_cache
      )

      # Normalize LT2 files to LT4 format for unified processing
      if original_format == :lt2
        Rails.logger.info('[Phase5Populator] Normalizing LT2 → LT4 format')
        @source_data = Import::Adapters::Layout2To4.normalize(data_hash: @source_data)
        Rails.logger.info('[Phase5Populator] Normalization complete')
      end

      # Build event_key → session_order mapping from Phase 4 data
      # This ensures we use the correct session assignments even if events were moved during editing
      build_event_session_mapping!

      # DEBUG logging
      Rails.logger.info('[Phase5Populator] Loaded phase files:')
      Rails.logger.info("  - source format: #{original_format} → normalized to LT4")
      Rails.logger.info("  - phase1_path: #{phase1_path}, exists: #{File.exist?(phase1_path)}")
      Rails.logger.info("  - phase2_path: #{phase2_path}, exists: #{File.exist?(phase2_path)}, teams: #{@phase2_data&.dig('data', 'teams')&.size || 0}")
      Rails.logger.info("  - phase3_path: #{phase3_path}, exists: #{File.exist?(phase3_path)}, swimmers: #{@phase3_data&.dig('data', 'swimmers')&.size || 0}")
      Rails.logger.info("  - phase4_path: #{phase4_path}, exists: #{File.exist?(phase4_path)}, event_mappings: #{@event_session_map.size}")
    end

    # Build mapping from event_key → session_order using Phase 4 data
    # This is the source of truth for session assignments after any edits
    def build_event_session_mapping!
      @event_session_map = {}
      return unless @phase4_data

      sessions = Array(@phase4_data.dig('data', 'sessions'))
      sessions.each do |session|
        session_order = session['session_order']
        events = Array(session['events'])
        events.each do |event|
          event_key = event['key']
          @event_session_map[event_key] = session_order if event_key.present?
        end
      end
    end

    # Get session_order for an event - use Phase 4 mapping if available, fall back to source data
    def session_order_for_event(event)
      event_key = build_event_key(event)
      @event_session_map[event_key] || event['sessionOrder'] || 1
    end

    # Detect source file format (LT2 or LT4) based on layoutType field
    def source_format
      @source_format ||= detect_source_format
    end

    def detect_source_format
      layout_type = source_data['layoutType']

      raise "Unknown source format: 'layoutType' field missing in #{source_path}" if layout_type.nil?

      case layout_type.to_i
      when 2
        :lt2
      when 4
        :lt4
      else
        raise "Unknown layoutType #{layout_type} in #{source_path}. Expected 2 (LT2) or 4 (LT4)"
      end
    end

    # Populate from LT4 format (events array)
    # Note: LT2 files are automatically normalized to LT4 format before this runs
    def populate_lt4_results!
      @rank_pool = {}
      populate_lt4_individual_results!
      bind_remaining_rows_by_swimmer!
      populate_lt4_relay_results!
      assign_computed_ranks!
      # NOTE: DSQ results keep rank=0 in DB; display sorting handled in view layer
    end

    def computed_ranks?(event)
      COMPUTED_RANK_SCOPES.include?(event['ranks'].to_s)
    end

    # Keeps a staged row of a marked event for #assign_computed_ranks! (by table and program key: the program key
    # holds event, category and gender, as resolved for this build).
    def pool_for_ranking!(event, record, result, program_key)
      return unless record && computed_ranks?(event)

      (@rank_pool[[record.class, program_key]] ||= []) << [record, ActiveModel::Type::Boolean.new.cast(result['out_of_race'])]
    end

    # Ranks the staged rows of each program of a marked event by timing: competition ranking (equal times share a
    # rank, the next rank skips: 1, 1, 3); a disqualified row, a row without a time and an out-of-race row get 0.
    # Runs on every Phase 5 build, so a gender or category resolved later (Phase 3 review) re-ranks the programs.
    # A row shared by two programs (the same import key) is ranked by the last one.
    def assign_computed_ranks!
      @rank_pool.each_value do |rows|
        totals = rows.uniq { |record, _| record.id }.map do |record, out_of_race|
          total = (record.minutes.to_i * 6000) + (record.seconds.to_i * 100) + record.hundredths.to_i
          [record, record.disqualified || out_of_race || !total.positive? ? nil : total]
        end
        ranked = totals.filter_map(&:last).sort
        totals.each do |record, total|
          rank = total ? ranked.bsearch_index { |time| time >= total } + 1 : 0
          record.update_columns(rank:) unless record.rank == rank # rubocop:disable Rails/SkipsModelValidations
          @stats[:ranks_computed] += 1 if total
        end
      end
    end

    # Populate MIR + Laps from source events array (LT4 format)
    def populate_lt4_individual_results!
      events = source_data['events'] || []

      events.each_with_index do |event, _event_idx|
        next if event['relay'] == true # Skip relay events for now

        distance = extract_distance(event)
        stroke = extract_stroke(event)
        if distance.blank? || stroke.blank?
          count_unmapped_event!(event)
          next
        end

        # Build event_key matching EventSolver's format (for Phase 4 mapping lookup)
        event_key = build_event_key(event)
        event_code = event_key # Use same for display and program key
        # Get session_order from Phase 4 mapping (reflects any edits made in Phase 4 review)
        session_order = session_order_for_event(event)
        results = Array(event['results'])

        results_x_event_tot = results.count
        results.each_with_index do |result, res_idx|
          integrated = data_integrator.integrate_individual_result(result: result, event: event)
          gender = integrated[:gender]
          category = integrated[:category] || result['category'] || result['categoryTypeCode'] || result['category_code']

          # Broadcast progress every event:
          broadcast_progress("Processing MIRs for event #{event_code} #{category} #{gender} (#{res_idx + 1}/#{results_x_event_tot})...",
                             res_idx + 1, results_x_event_tot)
          next if category.blank?

          # Find swimmer data from Phase 3 (returns both ID and full key when matched)
          swimmer_data = find_swimmer_data(result)
          swimmer_id = swimmer_data[:swimmer_id]
          swimmer_key = swimmer_data[:swimmer_key] # Full Phase 3 key if matched

          # Generate keys
          program_key = build_program_key(session_order, event_code, category, gender)
          @parity[program_key]['expected'] += 1
          team_key = build_team_key_from_result(result)
          import_key = GogglesDb::DataImportMeetingIndividualResult.build_import_key(program_key, swimmer_key)

          # Find team_id from phase files
          team_id = find_team_id(result)
          badge_id = find_badge_id(swimmer_key: swimmer_key, team_key: team_key, team_id: team_id)
          meeting_program_id = gender.present? ? find_meeting_program_id(session_order, event_code, category, gender) : nil
          @stats[:programs_matched] += 1 if meeting_program_id

          # Find existing MIR if all IDs present
          meeting_individual_result_id = find_existing_mir(meeting_program_id, swimmer_id, team_id)
          @stats[:mirs_matched] += 1 if meeting_individual_result_id

          # Parse timing from string format "M'SS.HH"
          timing_hash = parse_timing_string(result['timing'])

          # Create MIR record
          mir = create_mir_record(
            import_key: import_key,
            result: result,
            timing: timing_hash,
            swimmer_id: swimmer_id,
            swimmer_key: swimmer_key,
            team_id: team_id,
            badge_id: badge_id,
            team_key: team_key,
            meeting_program_id: meeting_program_id,
            meeting_program_key: program_key,
            meeting_individual_result_id: meeting_individual_result_id
          )

          next unless mir

          @parity[program_key]['staged'] += 1 if @last_record_created
          pool_for_ranking!(event, mir, result, program_key)
          # Create lap records
          create_lap_records(mir, result, import_key)

          # Register program in phase5 output (metadata only)
          add_to_programs(
            session_order: session_order,
            event_key: event_key,
            event_code: event_code,
            category: category,
            gender: gender,
            meeting_program_id: meeting_program_id,
            relay: false
          )
        end
      end
    end

    # Populate relay results from source events array (LT4 format)
    def populate_lt4_relay_results!
      events = source_data['events'] || []
      relay_events = events.select { |e| e['relay'] == true }
      total_relay = relay_events.size

      relay_events.each_with_index do |event, relay_idx|
        # Broadcast progress every relay event
        distance = extract_distance(event)
        stroke = extract_stroke(event)
        if distance.blank? || stroke.blank?
          count_unmapped_event!(event)
          next
        end

        # Build event_key matching EventSolver's format (for Phase 4 mapping lookup)
        event_key = build_event_key(event)
        event_code = event_key # Use same for display and program key
        # Get session_order from Phase 4 mapping (reflects any edits made in Phase 4 review)
        session_order = session_order_for_event(event)
        results = Array(event['results'])
        results_x_event_tot = results.size

        results.each_with_index do |result, res_idx|
          # Use data integrator to infer missing gender/category
          integrated = data_integrator.integrate_relay_result(result: result, event: event)

          # Use integrated values (with fallbacks)
          gender = integrated[:gender]
          category = integrated[:category] || result['category'] || result['categoryTypeCode'] || result['category_code']
          broadcast_progress("Processing MRR for #{event_code} #{category} #{gender} (#{relay_idx + 1}/#{total_relay}, #{res_idx + 1}/#{results_x_event_tot})...",
                             res_idx + 1, results_x_event_tot)
          next if category.blank?

          # Generate keys
          program_key = build_program_key(session_order, event_code, category, gender)
          @parity[program_key]['expected'] += 1
          team_key = build_team_key_from_result(result)
          timing_string = result['timing'] || '0'
          import_key = GogglesDb::DataImportMeetingRelayResult.build_import_key(program_key, team_key, timing_string)

          # Find entity IDs from phase files
          team_id = find_team_id(result)
          team_affiliation_id = find_team_affiliation_id(team_id, team_key: team_key)
          meeting_program_id = gender.present? ? find_meeting_program_id(session_order, event_code, category, gender) : nil
          @stats[:programs_matched] += 1 if meeting_program_id

          # Find existing MRR if all IDs present (for potential UPDATE)
          meeting_relay_result_id = find_existing_mrr(meeting_program_id, team_id) if meeting_program_id && team_id

          # Parse timing
          timing_hash = parse_timing_string(result['timing'])

          # Create MRR record
          mrr = create_mrr_record(
            import_key: import_key,
            result: result,
            timing_hash: timing_hash,
            team_id: team_id,
            team_affiliation_id: team_affiliation_id,
            team_key: team_key,
            meeting_program_id: meeting_program_id,
            meeting_program_key: program_key,
            meeting_relay_result_id: meeting_relay_result_id
          )

          next unless mrr

          @parity[program_key]['staged'] += 1 if @last_record_created
          @stats[:relay_results_created] += 1
          pool_for_ranking!(event, mrr, result, program_key)

          # Create relay swimmers and laps
          relay_swimmers_by_key = create_relay_swimmers(mrr, result, import_key, team_key: team_key)
          create_relay_laps(mrr, result, import_key, relay_swimmers_by_key: relay_swimmers_by_key)

          # Register program in phase5 output (metadata only)
          add_to_programs(
            session_order: session_order,
            event_key: event_key,
            event_code: event_code,
            category: category,
            gender: gender,
            meeting_program_id: meeting_program_id,
            relay: true
          )
        end
      end
    end

    # Extract distance from event hash
    def extract_distance(event)
      distance = event['distance'] || event['distanceInMeters'] || event['eventLength']
      return distance if distance.present?

      # Try to extract from eventCode
      code = event['eventCode'].to_s
      code.gsub(/[^0-9]/, '') if code.match?(/\A\d{2,4}[A-Z]{2}\z/)
    end

    # Extract stroke from event hash
    def extract_stroke(event)
      stroke = event['stroke'] || event['style'] || event['eventStroke']
      return stroke if stroke.present?

      # Try to extract from eventCode
      code = event['eventCode'].to_s
      code.gsub(/[^A-Z]/, '') if code.match?(/\A\d{2,4}[A-Z]{2}\z/)
    end

    # Build event key matching EventSolver's format for Phase 4 mapping
    # For relays: builds "S4X50MI" or "M4X50MI" (with gender prefix)
    # For individuals: returns "50SL", "100RA" etc.
    def build_event_key(event)
      is_relay = event['relay'] == true
      distance = extract_distance(event)
      stroke = extract_stroke(event)

      if is_relay
        # Build full relay code matching EventSolver format:
        # - M or F (same-sex) → prefix 'S'
        # - X (mixed) → prefix 'M'
        event_gender = (event['eventGender'] || event['gender'] || 'X').to_s.strip.upcase
        gender_prefix = event_gender == 'X' ? 'M' : 'S'
        # Normalize: 4x50 → 4X50
        normalized_distance = distance.to_s.gsub(/x/i, 'X').upcase
        "#{gender_prefix}#{normalized_distance}#{stroke}".upcase
      else
        event['eventCode'].presence || "#{distance}#{stroke}"
      end
    end

    # Build program key: "session_order-event_code-category-gender"
    # Example: "1-100SL-M45-M"
    def build_program_key(session_order, event_code, category, gender)
      "#{session_order}-#{event_code}-#{category}-#{gender}"
    end

    def result_disqualified?(result, rank_non_numeric:, timing_zero:)
      ActiveModel::Type::Boolean.new.cast(result['disqualified']) || rank_non_numeric || timing_zero
    end

    # The printed DSQ label ('disqualification_notes', e.g. "Partenza anticipata": the PDF extraction writes it) for
    # the staging 'notes' column, which the committers copy to 'disqualification_notes'; nil when the source has none.
    def disqualification_notes(result)
      result['disqualification_notes'].to_s.squish.presence&.truncate(500)
    end

    # Parse timing string to hash.
    # Delegates parsing to Parser::Timing to support the same timing formats
    # used across the import pipeline.
    #
    # Edge case: when timing is expressed as "M'SS" (no hundredths), we append
    # ".00" before parsing.
    def parse_timing_string(timing_str)
      return { minutes: 0, seconds: 0, hundredths: 0 } if timing_str.blank?

      # Remove spaces, normalize apostrophe.
      clean = timing_str.to_s.strip.gsub(/['`]/, "'")
      clean = "#{clean}.00" if clean.match?(/\A\d+'\d{1,2}\z/)

      parsed_timing = Parser::Timing.from_l2_result(clean)
      return { minutes: 0, seconds: 0, hundredths: 0 } if parsed_timing.blank?

      {
        minutes: parsed_timing.minutes,
        seconds: parsed_timing.seconds,
        hundredths: parsed_timing.hundredths
      }
    end

    # Build swimmer key from source result
    # Returns partial key for initial lookup: "LAST|FIRST|YEAR"
    # Handles TWO source formats:
    #   - WITH gender prefix: "F|ROSSI|Bianca|1950|CSI Ober Ferrari" (5 parts)
    #   - WITHOUT gender prefix: "ROSSI|Bianca|1950|CSI Ober Ferrari" (4 parts)
    def build_swimmer_key(result)
      swimmer_str = result['swimmer'] || result['swimmer_name'] || ''
      parts = swimmer_str.split('|')

      return swimmer_str if parts.size < 3

      # Detect format: if parts[0] is a single-char gender code (M/F) or empty, it's WITH gender prefix
      # Otherwise, parts[0] is the last_name (no gender prefix)
      if parts[0].match?(/\A[MF]?\z/i)
        # Format: gender|last|first|year|team (5 parts)
        return swimmer_str if parts.size < 4

        last_name = parts[1]
        first_name = parts[2]
        year = parts[3]
      else
        # Format: last|first|year|team (4 parts, no gender prefix)
        last_name = parts[0]
        first_name = parts[1]
        year = parts[2]
      end

      "#{last_name}|#{first_name}|#{year}"
    end

    def build_full_swimmer_key(result)
      swimmer_str = result['swimmer'] || result['swimmer_name'] || ''
      parts = swimmer_str.split('|')
      team_name = team_name_from_result(result)

      return swimmer_str if parts.size >= 4 && team_name_from_key(swimmer_str).present?
      return swimmer_str if parts.size < 3

      if parts[0].match?(/\A[MF]?\z/i)
        return swimmer_str if parts.size < 4

        last_name = parts[1]
        first_name = parts[2]
        year = parts[3]
        prefix = parts[0]
      else
        last_name = parts[0]
        first_name = parts[1]
        year = parts[2]
        prefix = nil
      end

      key = prefix.present? || parts[0].blank? ? "#{prefix}|#{last_name}|#{first_name}|#{year}" : "#{last_name}|#{first_name}|#{year}"
      team_name.present? ? "#{key}|#{team_name}" : key
    end

    def team_name_from_result(result)
      team_name = result['team'] || result['team_name'] || result['teamName']
      return team_name if team_name.present?

      team_name_from_key(result['swimmer'] || result['swimmer_name'])
    end

    def team_name_from_key(swimmer_key)
      parts = swimmer_key.to_s.split('|')
      return nil if parts.size < 4

      if parts[0].match?(/\A[MF]?\z/i)
        parts[4..]&.join('|').presence
      else
        parts[3..]&.join('|').presence
      end
    end

    # -------------------------------------------------------------------
    # Phase 2/3 lookup indexes (lazily built once per populate! run).
    # The finders below used to linear-scan these arrays per result, which is
    # O(results × entities); hash lookups keep the same first-match semantics.
    # -------------------------------------------------------------------

    def phase3_swimmers
      @phase3_swimmers ||= phase3_data&.dig('data', 'swimmers') || []
    end

    def phase3_swimmers_by_key
      @phase3_swimmers_by_key ||= phase3_swimmers.each_with_object({}) do |swimmer, index|
        index[swimmer['key']] ||= swimmer # first-wins, same as Enumerable#find
      end
    end

    def phase3_swimmers_by_partial_key
      @phase3_swimmers_by_partial_key ||= phase3_swimmers.each_with_object({}) do |swimmer, index|
        partial = normalize_to_partial_key(swimmer['key'])
        (index[partial] ||= []) << swimmer if partial
      end
    end

    def phase3_badges
      @phase3_badges ||= phase3_data&.dig('data', 'badges') || []
    end

    def phase3_badges_by_swimmer_key
      @phase3_badges_by_swimmer_key ||= phase3_badges.group_by { |badge| badge['swimmer_key'] }
    end

    def phase3_badges_by_swimmer_partial_key
      @phase3_badges_by_swimmer_partial_key ||= phase3_badges.each_with_object({}) do |badge, index|
        partial = normalize_to_partial_key(badge['swimmer_key'])
        (index[partial] ||= []) << badge if partial
      end
    end

    def phase3_badges_by_team_key
      @phase3_badges_by_team_key ||= phase3_badges.group_by { |badge| badge['team_key'].to_s.downcase }
    end

    def phase2_teams
      @phase2_teams ||= phase2_data&.dig('data', 'teams') || []
    end

    def phase2_teams_by_key
      @phase2_teams_by_key ||= phase2_teams.each_with_object({}) do |team, index|
        index[team['key']] ||= team
      end
    end

    # Combined name/editable_name index preserving the first-match order of
    # `teams.find { |t| t['name'] == name || t['editable_name'] == name }`
    def phase2_teams_by_name_or_editable_name
      @phase2_teams_by_name_or_editable_name ||= phase2_teams.each_with_object({}) do |team, index|
        index[team['name']] ||= team
        index[team['editable_name']] ||= team
      end
    end

    def phase2_affiliations
      @phase2_affiliations ||= phase2_data&.dig('data', 'team_affiliations') || []
    end

    def phase2_affiliations_by_team_id
      @phase2_affiliations_by_team_id ||= phase2_affiliations.group_by { |row| row['team_id'].to_i }
    end

    def phase2_affiliations_by_team_key
      @phase2_affiliations_by_team_key ||= phase2_affiliations.group_by { |row| row['team_key'].to_s.downcase }
    end
    # -------------------------------------------------------------------

    # Find swimmer data from phase 3: returns { swimmer_id:, swimmer_key: }
    # The returned swimmer_key is the FULL Phase 3 key (with gender prefix) when matched
    # This ensures stored keys are consistent with Phase 3 format
    def find_swimmer_data(result)
      full_key = build_full_swimmer_key(result)
      return { swimmer_id: nil, swimmer_key: full_key.presence || build_swimmer_key(result) } unless phase3_data

      partial_key = build_swimmer_key(result)
      return { swimmer_id: nil, swimmer_key: full_key.presence || partial_key } if partial_key.blank?

      swimmer = phase3_swimmers_by_key[full_key] || phase3_swimmers_by_key[partial_key] ||
                find_gender_inferred_swimmer(full_key)
      if swimmer&.dig('swimmer_id')
        Rails.logger.info("[Phase5Populator] Found swimmer_id=#{swimmer['swimmer_id']} for exact key=#{swimmer['key']}")
        return { swimmer_id: swimmer['swimmer_id'], swimmer_key: swimmer['key'] }
      end

      # Try partial key matching (ignoring gender prefix)
      normalized_partial = normalize_to_partial_key(partial_key)
      if normalized_partial
        matching_swimmers = phase3_swimmers_by_partial_key[normalized_partial] || []
        team_name = team_name_from_result(result)
        team_matches = matching_swimmers.select { |s| team_name.present? && team_name_from_key(s['key']).to_s.casecmp?(team_name.to_s) }
        matching_swimmers = team_matches if team_matches.any?

        if matching_swimmers.size == 1
          matched = matching_swimmers.first
          Rails.logger.info("[Phase5Populator] Found swimmer_id=#{matched['swimmer_id']} via partial match, using Phase3 key=#{matched['key']}")
          return { swimmer_id: matched['swimmer_id'], swimmer_key: matched['key'] }
        elsif matching_swimmers.size > 1
          with_id = matching_swimmers.one? { |s| s['swimmer_id'].to_i.positive? } ? matching_swimmers.find { |s| s['swimmer_id'].to_i.positive? } : nil
          if with_id
            Rails.logger.info("[Phase5Populator] Found swimmer_id=#{with_id['swimmer_id']} from multiple matches, using Phase3 key=#{with_id['key']}")
            return { swimmer_id: with_id['swimmer_id'], swimmer_key: with_id['key'] }
          end
        end
      end

      Rails.logger.warn("[Phase5Populator] No swimmer match found for key=#{partial_key}")
      { swimmer_id: nil, swimmer_key: full_key.presence || partial_key }
    end

    # A gender-less source key ("|LAST|FIRST||TEAM", e.g. a mixed relay member)
    # may have been rebuilt by Phase 3 with the inferred gender ("F|LAST|FIRST||TEAM").
    # Returns the Phase 3 swimmer only when exactly one of the M/F variants exists.
    def find_gender_inferred_swimmer(full_key)
      return nil unless full_key.to_s.start_with?('|')

      candidates = %w[M F].filter_map { |gender| phase3_swimmers_by_key["#{gender}#{full_key}"] }
      candidates.one? ? candidates.first : nil
    end

    # Find swimmer_id from phase 3 data using flexible key matching
    # Supports both exact match and partial matching (ignoring gender prefix)
    # @deprecated Use find_swimmer_data instead for both ID and full key
    def find_swimmer_id(swimmer_key)
      return nil unless phase3_data
      return nil if swimmer_key.blank?

      # Use unified flexible lookup
      swimmer_id = find_swimmer_id_by_key(swimmer_key)

      # DEBUG logging
      if swimmer_id
        Rails.logger.info("[Phase5Populator] Found swimmer_id=#{swimmer_id} for key=#{swimmer_key}")
      else
        Rails.logger.warn("[Phase5Populator] No swimmer_id found for key=#{swimmer_key}")
      end

      swimmer_id
    end

    # Find team_id from phase 2 data or phase 3 badges
    # First tries Phase 2 teams, then falls back to Phase 3 badges
    # Handles TWO source formats:
    #   - WITH gender prefix: "F|LAST|FIRST|YOB|TeamName" (5 parts)
    #   - WITHOUT gender prefix: "LAST|FIRST|YOB|TeamName" (4 parts)
    def find_team_id(result)
      team_name = result['team'] || result['team_name'] || result['teamName']

      # If no explicit team field, try to extract from swimmer string
      if team_name.blank?
        swimmer_str = result['swimmer'] || result['swimmer_name'] || ''
        parts = swimmer_str.split('|')

        # Detect format based on first part
        if parts[0].match?(/\A[MF]?\z/i)
          # Format: gender|last|first|year|team (5 parts)
          team_name = parts[4] if parts.size >= 5
        elsif parts.size >= 4
          # Format: last|first|year|team (4 parts, no gender prefix)
          team_name = parts[3]
        end
      end

      # Try Phase 2 team lookup first (if we have a team_name)
      if team_name.present? && phase2_data
        # Match by key first (exact match), then try name/editable_name
        team = phase2_teams_by_key[team_name] ||
               phase2_teams_by_name_or_editable_name[team_name]
        team_id = team&.dig('team_id')

        if team_id
          Rails.logger.info("[Phase5Populator] Found team_id=#{team_id} from phase2 for team_name=#{team_name}")
          return team_id
        end
      end

      # Fallback: Try to find team_id from Phase 3 badges using swimmer key
      # This works even if team_name is blank - we match by swimmer
      if phase3_data
        swimmer_key = build_full_swimmer_key(result)
        badge_team_id = find_team_id_from_badges(swimmer_key, team_name)

        if badge_team_id
          Rails.logger.info("[Phase5Populator] Found team_id=#{badge_team_id} from phase3 badge for swimmer_key=#{swimmer_key}")
          return badge_team_id
        end
      end

      Rails.logger.warn("[Phase5Populator] No team_id found for team_name=#{team_name.presence || 'N/A'}")
      nil
    end

    # Find team_id from Phase 3 badges using swimmer key or team key
    def find_team_id_from_badges(swimmer_key, team_name)
      return nil unless phase3_data

      badge = (phase3_badges_by_swimmer_key[swimmer_key] || []).find do |b|
        b['team_id'].to_i.positive? &&
          (team_name.blank? || b['team_key'].to_s.casecmp?(team_name.to_s))
      end
      return badge['team_id'] if badge

      partial_key = normalize_to_partial_key(swimmer_key)
      if partial_key
        badge = (phase3_badges_by_swimmer_partial_key[partial_key] || []).find do |b|
          next false unless b['team_id'].to_i.positive?

          team_name.blank? || b['team_key'].to_s.casecmp?(team_name.to_s) || team_name_from_key(b['swimmer_key']).to_s.casecmp?(team_name.to_s)
        end
        return badge['team_id'] if badge
      end

      # Fallback: find by team_key matching team_name
      badge = (phase3_badges_by_team_key[team_name.to_s.downcase] || []).find do |b|
        (b['team_key'] == team_name || b['team_key']&.downcase == team_name&.downcase) &&
          b['team_id'].to_i.positive?
      end

      badge&.dig('team_id')
    end

    def find_badge_id(swimmer_key:, team_key:, team_id: nil)
      return nil if swimmer_key.blank?

      if phase3_data
        exact_badge = (phase3_badges_by_swimmer_key[swimmer_key] || []).find do |b|
          next false unless b['badge_id'].to_i.positive?

          if team_id.to_i.positive?
            b['team_id'].to_i == team_id.to_i
          else
            b['team_key'].to_s.casecmp?(team_key.to_s)
          end
        end
        return exact_badge['badge_id'] if exact_badge

        partial_key = normalize_to_partial_key(swimmer_key)
        if partial_key
          badge = (phase3_badges_by_swimmer_partial_key[partial_key] || []).find do |b|
            next false unless b['badge_id'].to_i.positive?

            if team_id.to_i.positive?
              b['team_id'].to_i == team_id.to_i
            else
              b['team_key'].to_s.casecmp?(team_key.to_s)
            end
          end
          return badge['badge_id'] if badge
        end
      end

      nil
    end

    def find_team_affiliation_id(team_id, team_key: nil)
      return nil unless phase2_data

      season_id = phase1_data&.dig('data', 'season_id').to_i
      candidates =
        if team_id.to_i.positive?
          phase2_affiliations_by_team_id[team_id.to_i] || []
        elsif team_key.present?
          phase2_affiliations_by_team_key[team_key.to_s.downcase] || []
        else
          []
        end

      affiliation = candidates.find do |row|
        next false unless row['team_affiliation_id'].to_i.positive?
        next false if season_id.to_i.positive? && row['season_id'].to_i.positive? && row['season_id'].to_i != season_id

        if team_id.to_i.positive?
          row['team_id'].to_i == team_id.to_i
        elsif team_key.present?
          row['team_key'].to_s.casecmp?(team_key.to_s)
        else
          false
        end
      end

      affiliation&.dig('team_affiliation_id')
    end

    # Find meeting_program_id by matching against existing database records.
    # Memoized per (session, event, category, gender): every result in a program
    # shares the same key, so each program resolves at most once per populate! run.
    def find_meeting_program_id(session_order, event_code, category, gender)
      @meeting_program_ids ||= {}
      key = [session_order.to_i, event_code, category, gender]
      @meeting_program_ids.fetch(key) do
        @meeting_program_ids[key] = resolve_meeting_program_id(session_order, event_code, category, gender)
      end
    end

    # First tries to use existing event ID from phase4 data, then falls back to DB lookup
    # Matches: MeetingEvent (from phase4 ID or by session + event_type) → MeetingProgram (by event + category + gender)
    def resolve_meeting_program_id(session_order, event_code, category, gender)
      return nil unless phase1_data && phase4_data

      # Step 1: Try to find existing meeting_event_id from phase4 data first
      meeting_event_id = find_meeting_event_id_from_phase4(session_order, event_code)

      # Step 2: If not found in phase4, do database lookup as fallback
      unless meeting_event_id
        # Parse event_code to get event_type_id
        is_relay = event_code.match?(/\A[SM]\d+X\d+[A-Z]{2}\z/i)
        event_type = is_relay ? parse_relay_event_type(event_code) : parse_event_type(event_code)
        return nil unless event_type

        # Find meeting_session_id from phase 1 data
        sessions = phase1_data.dig('data', 'meeting_session') || []
        session = sessions.find { |s| s['session_order'].to_i == session_order.to_i }
        meeting_session_id = session&.dig('id')
        return nil unless meeting_session_id

        # Find MeetingEvent from database
        meeting_event = GogglesDb::MeetingEvent
                        .where(meeting_session_id: meeting_session_id, event_type_id: event_type.id)
                        .first
        meeting_event_id = meeting_event&.id
      end
      return nil unless meeting_event_id

      # Step 3: Parse category and gender to get type IDs (need season_id for correct CategoryType)
      season_id = phase1_data.dig('data', 'season_id')
      category_type = parse_category_type(category, season_id)
      gender_type = parse_gender_type(gender)
      return nil unless category_type && gender_type

      # Step 4: Find MeetingProgram
      meeting_program = GogglesDb::MeetingProgram
                        .where(
                          meeting_event_id: meeting_event_id,
                          category_type_id: category_type.id,
                          gender_type_id: gender_type.id
                        )
                        .first

      meeting_program&.id
    end

    # Find meeting_event_id from phase4 data by session_order and event_code
    def find_meeting_event_id_from_phase4(session_order, event_code)
      return nil unless phase4_data

      sessions = Array(phase4_data.dig('data', 'sessions'))
      session = sessions.find { |s| s['session_order'].to_i == session_order.to_i }
      return nil unless session

      events = Array(session['events'])
      # Match by event code (for individual events like "50SL") or relay code (for relays like "S4X50SL")
      event = events.find do |e|
        e['key'] == event_code ||
          (e['distance'] && e['stroke'] && "#{e['distance']}#{e['stroke']}" == event_code)
      end

      event&.dig('id') # This is the meeting_event_id matched by EventSolver
    end

    # Parse event code to EventType (e.g., "200RA" → 200m Breaststroke)
    def parse_event_type(event_code)
      return nil if event_code.blank?

      # Extract distance and stroke code from event_code
      # Format: "200RA", "100SL", "50FA", etc.
      match = event_code.match(/\A(\d{2,4})([A-Z]{2})\z/)
      return nil unless match

      distance = match[1].to_i
      stroke_code = match[2]

      # Stroke codes are already in the correct 2-letter format
      # SL = Stile Libero (Freestyle)
      # DO = Dorso (Backstroke)
      # RA = Rana (Breaststroke)
      # FA = Farfalla (Butterfly)
      # MI = Misti (Individual Medley)
      # MX = Mista (Mixed)

      # Find StrokeType directly by the 2-letter code
      stroke_type = GogglesDb::StrokeType.find_by(code: stroke_code)
      return nil unless stroke_type

      # Filter to individual events (not relays) within standard distances
      GogglesDb::EventType
        .where(length_in_meters: distance, stroke_type_id: stroke_type.id, relay: false)
        .where('length_in_meters <= 1500')
        .first
    end

    # Parse relay event code to EventType (e.g., "S4X50SL" → 4x50m Freestyle Relay)
    # Relay codes: [S|M]<participants>X<phase_length><stroke>
    # - S = same-sex relay, M = mixed-gender relay
    # - Example: "S4X50SL" = same-sex 4x50m freestyle
    def parse_relay_event_type(event_code)
      return nil if event_code.blank?

      # Match relay format: S4X50SL, M4X50MI, etc.
      match = event_code.match(/\A([SM])(\d+)X(\d+)([A-Z]{2})\z/i)
      return nil unless match

      # gender_prefix = match[1] # S or M (not used for EventType lookup)
      # participants = match[2].to_i
      phase_length = match[3].to_i
      stroke_code = match[4].upcase

      # Find StrokeType by code
      stroke_type = GogglesDb::StrokeType.find_by(code: stroke_code)
      return nil unless stroke_type

      # Find relay EventType by code (exact match is best for relays)
      GogglesDb::EventType.find_by(code: event_code.upcase, relay: true) ||
        GogglesDb::EventType.where(
          phase_length_in_meters: phase_length,
          stroke_type_id: stroke_type.id,
          relay: true
        ).first
    end

    # Parse category code to CategoryType (e.g., "M75" → Master 75-79)
    def parse_category_type(category, season_id = nil)
      return nil if category.blank?

      # Category format: "M75", "M45", "U25", etc.
      code = category.to_s.strip
      if season_id
        category_types_by_code(season_id)[code.upcase]
      else
        # Rare path when the season is unknown: memoize the per-code query
        @category_types_without_season ||= {}
        @category_types_without_season.fetch(code) do
          @category_types_without_season[code] = GogglesDb::CategoryType.find_by(code: code)
        end
      end
    end

    # CategoryTypes are a small per-season reference table: preload once per
    # season instead of hitting the DB for every result.
    # Indexed by upcased code to match the DB's case-insensitive lookup.
    def category_types_by_code(season_id)
      @category_types_by_code ||= {}
      @category_types_by_code[season_id] ||=
        GogglesDb::CategoryType.where(season_id: season_id).index_by { |category_type| category_type.code.to_s.upcase }
    end

    # Parse gender code to GenderType (e.g., "F" → Female, "M" → Male)
    def parse_gender_type(gender)
      return nil if gender.blank?

      gender_types_by_code[gender.to_s.strip.upcase]
    end

    # GenderTypes are a tiny reference table: preload once.
    def gender_types_by_code
      @gender_types_by_code ||=
        GogglesDb::GenderType.all.index_by { |gender_type| gender_type.code.to_s.upcase }
    end

    # Find existing MeetingIndividualResult for UPDATE operations (the exact pass)
    # Requires all 3 IDs to be present (meeting_program_id, swimmer_id, team_id): the first (lowest id) MIR of the
    # same swimmer and team in the program. A row left unbound here (a new team, a team changed by the import) may
    # still be bound by #bind_remaining_rows_by_swimmer!.
    def find_existing_mir(meeting_program_id, swimmer_id, team_id)
      return nil if meeting_program_id.nil? || swimmer_id.nil? || team_id.nil?

      Array(existing_mirs_for_program(meeting_program_id)[swimmer_id]).find { |mir_team_id, _id| mir_team_id == team_id }&.last
    end

    # Lazily preloads the existing MIRs of a program as
    # { swimmer_id => [[team_id, mir_id], ...] } (ordered by id): one query per program instead of one
    # per result. (Data imported by populate! never adds real MIR rows, so the
    # map stays coherent for the whole run.)
    def existing_mirs_for_program(meeting_program_id)
      @existing_mirs_for_program ||= {}
      @existing_mirs_for_program[meeting_program_id] ||= GogglesDb::MeetingIndividualResult
                                                         .where(meeting_program_id: meeting_program_id)
                                                         .order(:id)
                                                         .pluck(:swimmer_id, :team_id, :id)
                                                         .each_with_object({}) do |(swimmer_id, team_id, id), index|
                                                           (index[swimmer_id] ||= []) << [team_id, id]
                                                         end
    end

    def reset_binding_stats!
      @stats.merge!(binding_version: BINDING_VERSION, cross_team_bindings: 0, ambiguous_bindings: [], ambiguous_bindings_count: 0)
    end

    # Second binding pass, run right after the individual rows are staged (inside the populate transaction).
    # Within one meeting a swimmer swims for one team, and the import decides which: a staged row left unbound by the
    # exact pass (its team is new, nil id, or differs from the team of the existing result) is bound to the existing
    # result of the same swimmer in the same program whatever its team, but only when the pairing is unique: exactly
    # one unbound row of this source and exactly one existing result not yet claimed by a row of this source.
    # Any other mix with candidates is recorded as an ambiguous binding (stats) and never bound: the Phase 5 verdict
    # blocks on it (DataFix::Verdicts::Phase5, 'ambiguous_mir_bindings'). The row keeps its own (import) team.
    def bind_remaining_rows_by_swimmer!
      reset_binding_stats!
      staged = GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: source_path)
      claimed = staged.where.not(meeting_individual_result_id: nil).distinct.pluck(:meeting_individual_result_id).to_set
      unbound = staged.where(meeting_individual_result_id: nil).where.not(swimmer_id: nil).where.not(meeting_program_id: nil)
                      .order(:id).to_a
      unbound.group_by(&:meeting_program_id).each do |meeting_program_id, program_rows|
        existing = existing_mirs_for_program(meeting_program_id)
        program_rows.group_by(&:swimmer_id).each do |swimmer_id, rows|
          mir_ids = Array(existing[swimmer_id]).map(&:last).uniq.reject { |mir_id| claimed.include?(mir_id) }
          next if mir_ids.empty?

          if rows.size == 1 && mir_ids.size == 1
            bind_row_across_teams!(rows.first, mir_ids.first)
            claimed << mir_ids.first
          else
            record_ambiguous_binding!(meeting_program_id:, swimmer_id:, import_keys: rows.map(&:import_key), mir_ids:)
          end
        end
      end
    end

    def bind_row_across_teams!(row, mir_id)
      row.update_columns(meeting_individual_result_id: mir_id) # rubocop:disable Rails/SkipsModelValidations
      @stats[:mirs_matched] += 1
      @stats[:cross_team_bindings] += 1
    end

    def record_ambiguous_binding!(**entry)
      @stats[:ambiguous_bindings_count] += 1
      @stats[:ambiguous_bindings] << entry if @stats[:ambiguous_bindings].size < AMBIGUOUS_BINDINGS_LIMIT
    end

    # Returns the DataImport record for import_key: the one already created in
    # this run when the key repeats, otherwise a fresh create! (the tables were
    # just truncated, so the old find_or_create_by! SELECT almost always missed).
    # Sets @last_record_created (true only for a row created by this call).
    #
    # A RecordNotUnique means the key is already staged: when the existing row belongs to ANOTHER source
    # (phase_file_path), the collision is recorded in stats[:collisions] and nil is returned (the other source's
    # row is never reused); otherwise the existing row is returned.
    def create_import_record!(klass, import_key, &)
      @last_record_created = false
      created = (@created_import_records ||= {})[klass.name] ||= {}
      return created[import_key] if created.key?(import_key)

      created[import_key] = klass.create!(import_key: import_key, &)
      @last_record_created = true
      created[import_key]
    rescue ActiveRecord::RecordInvalid => e
      # (the model validates the key uniqueness: the usual signal of a key staged by another source)
      raise unless e.record.errors.of_kind?(:import_key, :taken)

      existing_or_collision(klass, import_key, created)
    rescue ActiveRecord::RecordNotUnique
      existing_or_collision(klass, import_key, created)
    end

    # Row already staged under +import_key+: nil (+ a recorded collision) when it belongs to another source,
    # the row itself otherwise.
    def existing_or_collision(klass, import_key, created)
      existing = klass.find_by(import_key: import_key)
      if existing && existing.phase_file_path.present? && existing.phase_file_path != source_path
        (@stats[:collisions] ||= []) << { import_key:, other_source: existing.phase_file_path, table: klass.table_name }
        return created[import_key] = nil
      end

      created[import_key] ||= existing
    end

    # Source results of an event that can't be mapped (no distance/stroke): counted as expected rows that will
    # never be staged (reported by the parity check).
    def count_unmapped_event!(event)
      results = Array(event['results'])
      return if results.empty?

      key = "unmapped:#{event['eventCode'] || event['code'] || event['eventDescription'] || '?'}"
      @parity[key]['expected'] += results.size
    end

    def parity_report
      expected = @parity.values.sum { |row| row['expected'] }
      staged = @parity.values.sum { |row| row['staged'] }
      mismatched = @parity.filter_map { |key, row| "#{key}: #{row['staged']}/#{row['expected']}" if row['staged'] != row['expected'] }
      { 'expected' => expected, 'staged' => staged, 'mismatched_programs' => mismatched.first(100) }
    end

    # Create MIR record
    def create_mir_record(import_key:, result:, timing:, swimmer_id:, swimmer_key:, team_id:, badge_id:, team_key:, meeting_program_id:, meeting_program_key:,
                          meeting_individual_result_id:)
      # DEBUG logging
      Rails.logger.info("[Phase5Populator] Creating MIR: import_key=#{import_key}, swimmer_id=#{swimmer_id}, team_id=#{team_id}, program_id=#{meeting_program_id}")

      raw_rank = result['ranking'] || result['rank'] || result['position'] || result['pos']
      rank_int = raw_rank.to_i
      rank_non_numeric = raw_rank.present? && raw_rank.to_s !~ /^\d+$/

      timing_zero = timing[:minutes].to_i.zero? && timing[:seconds].to_i.zero? && timing[:hundredths].to_i.zero?

      disqualified_flag = result_disqualified?(result, rank_non_numeric:, timing_zero:)

      # create! directly (table was just truncated); create_import_record!
      # keeps find_or_create semantics for duplicate keys without a per-row SELECT
      mir = create_import_record!(GogglesDb::DataImportMeetingIndividualResult, import_key) do |record|
        record.phase_file_path = source_path
        # DB foreign keys (may be nil for unmatched entities)
        record.meeting_program_id = meeting_program_id
        record.swimmer_id = swimmer_id
        record.team_id = team_id
        record.badge_id = badge_id
        record.meeting_individual_result_id = meeting_individual_result_id
        # String keys for referencing entities when IDs are nil
        record.swimmer_key = swimmer_key
        record.team_key = team_key
        record.meeting_program_key = meeting_program_key
        # Result data
        record.rank = rank_int
        record.minutes = timing[:minutes]
        record.seconds = timing[:seconds]
        record.hundredths = timing[:hundredths]
        record.disqualified = disqualified_flag
        record.disqualification_code_type_id = result['disqualification_code']
        record.notes = disqualification_notes(result)
        record.out_of_race = ActiveModel::Type::Boolean.new.cast(result['out_of_race']) || false if result.key?('out_of_race')
        record.standard_points = result['standard_points'].to_f
        record.meeting_points = result['meeting_points'].to_f
        record.reaction_time = result['reaction_time'].to_f
      end
      return nil unless mir

      @stats[:mir_created] += 1
      mir
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      @stats[:errors] << "MIR error for #{import_key}: #{e.message}"
      nil
    end

    # Create lap records for a given MIR
    # Computes both delta timing and from_start timing
    def create_lap_records(_mir, result, mir_import_key)
      laps = result['laps'] || []
      previous_from_start = { minutes: 0, seconds: 0, hundredths: 0 }

      laps.each do |lap|
        # Parse distance: "50m" → 50
        distance_str = lap['distance'] || lap['length_in_meters'] || lap['lengthInMeters'] || lap['length']
        length = distance_str.to_s.gsub(/\D/, '').to_i
        next if length.zero?

        # Parse lap timing from source (this is "from_start" timing)
        from_start = parse_timing_string(lap['timing'])

        # Compute delta timing: current_from_start - previous_from_start
        delta = compute_timing_delta(from_start, previous_from_start)

        lap_import_key = GogglesDb::DataImportLap.build_import_key(mir_import_key, length)

        # create! directly (table was just truncated); see create_import_record!
        create_import_record!(GogglesDb::DataImportLap, lap_import_key) do |record|
          record.parent_import_key = mir_import_key
          record.meeting_individual_result_key = mir_import_key # Parent MIR reference
          record.phase_file_path = source_path
          record.meeting_individual_result_id = nil # Will be set in phase 6
          record.length_in_meters = length
          # Delta timing (default columns)
          record.minutes = delta[:minutes]
          record.seconds = delta[:seconds]
          record.hundredths = delta[:hundredths]
          # From-start timing (cumulative from race start)
          record.minutes_from_start = from_start[:minutes]
          record.seconds_from_start = from_start[:seconds]
          record.hundredths_from_start = from_start[:hundredths]
          record.reaction_time = lap['reaction_time'].to_f
        end
        @stats[:laps_created] += 1

        # Update previous timing for next iteration
        previous_from_start = from_start
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
        @stats[:errors] << "Lap error for #{lap_import_key}: #{e.message}"
      end
    end

    # Compute delta timing: current - previous
    # Uses Timing wrapper for accurate subtraction
    def compute_timing_delta(current, previous)
      current_timing = Timing.new(
        minutes: current[:minutes],
        seconds: current[:seconds],
        hundredths: current[:hundredths]
      )
      previous_timing = Timing.new(
        minutes: previous[:minutes],
        seconds: previous[:seconds],
        hundredths: previous[:hundredths]
      )
      delta_timing = current_timing - previous_timing

      {
        minutes: delta_timing.minutes,
        seconds: delta_timing.seconds,
        hundredths: delta_timing.hundredths
      }
    end

    # Compute cumulative timing: sum of timing1 + timing2
    # Uses Timing wrapper for accurate addition with overflow handling
    def compute_timing_sum(timing1, timing2)
      timing1_obj = Timing.new(
        minutes: timing1[:minutes],
        seconds: timing1[:seconds],
        hundredths: timing1[:hundredths]
      )
      timing2_obj = Timing.new(
        minutes: timing2[:minutes],
        seconds: timing2[:seconds],
        hundredths: timing2[:hundredths]
      )
      sum_timing = timing1_obj + timing2_obj

      {
        minutes: sum_timing.minutes,
        seconds: sum_timing.seconds,
        hundredths: sum_timing.hundredths
      }
    end

    # Build team key from result (for both individual and relay events)
    # Handles TWO source formats:
    #   - WITH gender prefix: "F|LAST|FIRST|YOB|TeamName" (5 parts, team at index 4)
    #   - WITHOUT gender prefix: "LAST|FIRST|YOB|TeamName" (4 parts, team at index 3)
    def build_team_key_from_result(result)
      team_name = result['team'] || result['team_name'] || result['teamName']

      # If no explicit team field, try to extract from swimmer string
      if team_name.blank?
        swimmer_str = result['swimmer'] || result['swimmer_name'] || ''
        parts = swimmer_str.split('|')

        # Detect format based on first part
        if parts[0].match?(/\A[MF]?\z/i)
          # Format: gender|last|first|year|team (5 parts)
          team_name = parts[4] if parts.size >= 5
        elsif parts.size >= 4
          # Format: last|first|year|team (4 parts, no gender prefix)
          team_name = parts[3]
        end
      end

      (team_name || '').strip
    end

    # Find existing MeetingRelayResult for UPDATE operations
    def find_existing_mrr(meeting_program_id, team_id)
      return nil unless meeting_program_id && team_id

      existing_mrrs_for_program(meeting_program_id)[team_id]
    end

    # Lazily preloads the existing MRRs of a program as { team_id => mrr_id }:
    # one query per program instead of one per result.
    def existing_mrrs_for_program(meeting_program_id)
      @existing_mrrs_for_program ||= {}
      @existing_mrrs_for_program[meeting_program_id] ||= GogglesDb::MeetingRelayResult
                                                         .where(meeting_program_id: meeting_program_id)
                                                         .order(:id)
                                                         .pluck(:team_id, :id)
                                                         .each_with_object({}) do |(team_id, id), index|
                                                           index[team_id] ||= id
                                                         end
    end

    # Find an existing relay swimmer by its stable parent, swimmer, and order identity.
    def find_existing_mrs(meeting_relay_result_id, swimmer_id, relay_order)
      return nil unless meeting_relay_result_id.to_i.positive? && swimmer_id.to_i.positive?

      GogglesDb::MeetingRelaySwimmer
        .where(
          meeting_relay_result_id: meeting_relay_result_id,
          swimmer_id: swimmer_id,
          relay_order: relay_order
        )
        .pick(:id)
    end

    # Find an existing sub-fractional relay lap by its stable parent and distance identity.
    def find_existing_relay_lap(meeting_relay_swimmer_id, length_in_meters)
      return nil unless meeting_relay_swimmer_id.to_i.positive? && length_in_meters.to_i.positive?

      GogglesDb::RelayLap
        .where(
          meeting_relay_swimmer_id: meeting_relay_swimmer_id,
          length_in_meters: length_in_meters
        )
        .pick(:id)
    end

    # Create MRR record
    def create_mrr_record(import_key:, result:, timing_hash:, team_id:, team_affiliation_id:,
                          team_key:, meeting_program_id:, meeting_program_key:, meeting_relay_result_id:)
      raw_rank = result['ranking'] || result['rank'] || result['pos']
      rank_int = raw_rank.to_i
      rank_non_numeric = raw_rank.present? && raw_rank.to_s !~ /^\d+$/

      timing_zero = timing_hash[:minutes].to_i.zero? && timing_hash[:seconds].to_i.zero? && timing_hash[:hundredths].to_i.zero?

      disqualified_flag = result_disqualified?(result, rank_non_numeric:, timing_zero:)

      # create! directly (table was just truncated); see create_import_record!
      create_import_record!(GogglesDb::DataImportMeetingRelayResult, import_key) do |mrr|
        mrr.phase_file_path = source_path
        # DB foreign keys (may be nil for unmatched entities)
        mrr.meeting_relay_result_id = meeting_relay_result_id
        mrr.meeting_program_id = meeting_program_id
        mrr.team_id = team_id
        mrr.team_affiliation_id = team_affiliation_id
        # String keys for referencing entities when IDs are nil
        mrr.team_key = team_key
        mrr.meeting_program_key = meeting_program_key
        # Result data
        mrr.rank = rank_int
        mrr.minutes = timing_hash[:minutes]
        mrr.seconds = timing_hash[:seconds]
        mrr.hundredths = timing_hash[:hundredths]
        mrr.disqualified = disqualified_flag
        mrr.notes = disqualification_notes(result)
        mrr.out_of_race = ActiveModel::Type::Boolean.new.cast(result['out_of_race']) || false if result.key?('out_of_race')
        mrr.standard_points = (result['standard_points'] || result['standardPoints'] || 0).to_f
        mrr.meeting_points = (result['meeting_points'] || result['meetingPoints'] || 0).to_f
      end
    rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
      @stats[:errors] << "MRR error for #{import_key}: #{e.message}"
      nil
    end

    # Create relay swimmer records for a given MRR
    # Uses lap data to extract swimmer info and timing
    def create_relay_swimmers(mrr, result, mrr_import_key, team_key:)
      laps = result['laps'] || []
      existing_mrr_id = mrr.meeting_relay_result_id
      relay_swimmers_by_key = {}

      laps.each_with_index do |lap, idx|
        relay_order = idx + 1

        # Find swimmer data from Phase 3 (returns both ID and full key when matched)
        # Builds a mock result hash for the lap swimmer
        lap_result = { 'swimmer' => lap['swimmer'] }
        swimmer_data = find_swimmer_data(lap_result)
        swimmer_id = swimmer_data[:swimmer_id]
        swimmer_key = swimmer_data[:swimmer_key] # Full Phase 3 key if matched
        badge_id = find_badge_id(swimmer_key: swimmer_key, team_key: team_key)
        existing_mrs_id = find_existing_mrs(existing_mrr_id, swimmer_id, relay_order)

        # Parse lap timing for MRS (each lap is the swimmer's leg timing; nil when the source marks it unknown)
        delta = unknown_split?(lap) ? UNKNOWN_TIMING : parse_timing_string(lap['delta'])

        # Extract distance from lap
        distance_str = lap['distance'] || lap['length_in_meters'] || lap['lengthInMeters']
        length = distance_str.to_s.gsub(/\D/, '').to_i

        rs_import_key = "#{mrr_import_key}-swimmer#{relay_order}"

        # create! directly (table was just truncated); see create_import_record!
        relay_swimmers_by_key[rs_import_key] = create_import_record!(GogglesDb::DataImportMeetingRelaySwimmer, rs_import_key) do |rs|
          rs.parent_import_key = mrr_import_key
          rs.phase_file_path = source_path
          # DB foreign keys (may be nil for unmatched entities)
          rs.meeting_relay_result_id = existing_mrr_id
          rs.meeting_relay_swimmer_id = existing_mrs_id
          rs.swimmer_id = swimmer_id
          rs.badge_id = badge_id
          # String keys for referencing entities when IDs are nil (Full Phase 3 key if matched)
          rs.swimmer_key = swimmer_key
          rs.meeting_relay_result_key = mrr_import_key
          # Leg data
          rs.relay_order = relay_order
          rs.length_in_meters = length
          rs.minutes = delta[:minutes]
          rs.seconds = delta[:seconds]
          rs.hundredths = delta[:hundredths]
        end

        @stats[:relay_swimmers_created] += 1
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
        @stats[:errors] << "RelaySwimmer error for #{rs_import_key}: #{e.message}"
      end

      relay_swimmers_by_key
    end

    # True for a relay leg whose split the source marks as unknown ('delta' => '': the PDF extraction, when the
    # PDF prints no time for that leg). A leg without the 'delta' key keeps the 'timing' fallback.
    def unknown_split?(lap)
      lap['delta'].is_a?(String) && lap['delta'].strip.empty?
    end

    # [delta, from_start] of a relay leg. Known splits: delta from 'delta' (else 'timing'), from start = previous +
    # delta. An unknown split: delta nil, from start = the leg's 'timing' (the cumulative time) or nil; after an
    # unknown cumulative the next from start is its own 'timing' or nil as well.
    def relay_lap_timings(lap, previous_from_start)
      cumulative = parse_timing_string(lap['timing']) if lap['timing'].present?
      return [UNKNOWN_TIMING, cumulative || UNKNOWN_TIMING] if unknown_split?(lap)

      delta = parse_timing_string(lap['delta'] || lap['timing'])
      return [delta, cumulative || UNKNOWN_TIMING] if previous_from_start[:minutes].nil?

      [delta, compute_timing_sum(previous_from_start, delta)]
    end

    # Create relay lap records for a given MRR
    # relay_swimmers_by_key reuses the just-created MRS rows instead of re-querying per leg
    def create_relay_laps(mrr, result, mrr_import_key, relay_swimmers_by_key: nil)
      laps = result['laps'] || []
      previous_from_start = { minutes: 0, seconds: 0, hundredths: 0 }

      laps.each_with_index do |lap, idx|
        relay_order = idx + 1

        # Parse distance: "50m" → 50
        distance_str = lap['distance'] || lap['length_in_meters'] || lap['lengthInMeters']
        length = distance_str.to_s.gsub(/\D/, '').to_i
        next if length.zero?

        # Parse delta (split time) from source
        # Real LT4 relay data has only 'delta', not cumulative 'timing'
        delta, from_start = relay_lap_timings(lap, previous_from_start)

        lap_import_key = "#{mrr_import_key}-lap#{relay_order}"
        # Reference the relay swimmer for this leg
        relay_swimmer_import_key = "#{mrr_import_key}-swimmer#{relay_order}"

        relay_swimmer = relay_swimmers_by_key&.[](relay_swimmer_import_key) ||
                        GogglesDb::DataImportMeetingRelaySwimmer.find_by(
                          import_key: relay_swimmer_import_key,
                          phase_file_path: source_path
                        )
        existing_relay_lap_id = find_existing_relay_lap(
          relay_swimmer&.meeting_relay_swimmer_id,
          length
        )

        # create! directly (table was just truncated); see create_import_record!
        create_import_record!(GogglesDb::DataImportRelayLap, lap_import_key) do |record|
          record.parent_import_key = mrr_import_key
          record.phase_file_path = source_path
          # DB foreign keys (may be nil for unmatched entities)
          record.meeting_relay_result_id = mrr.meeting_relay_result_id
          record.relay_lap_id = existing_relay_lap_id
          # String key for referencing parent relay swimmer
          record.meeting_relay_swimmer_key = relay_swimmer_import_key
          # Lap data
          record.length_in_meters = length
          record.minutes = delta[:minutes]
          record.seconds = delta[:seconds]
          record.hundredths = delta[:hundredths]
          record.minutes_from_start = from_start[:minutes]
          record.seconds_from_start = from_start[:seconds]
          record.hundredths_from_start = from_start[:hundredths]
        end

        @stats[:relay_laps_created] += 1
        previous_from_start = from_start
      rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique => e
        @stats[:errors] << "RelayLap error for #{lap_import_key}: #{e.message}"
      end
    end

    # Find swimmer_id from phase 3 using flexible key matching
    # Supports matching by partial key (ignoring gender prefix)
    # Phase 3 keys: "F|ANTONIOLI|Manuela|1983" or "|ANGELINI|Giulio|2002"
    # Lookup keys: "ANTONIOLI|Manuela|1983" (without gender)
    def find_swimmer_id_by_key(swimmer_key)
      return nil if swimmer_key.blank?

      # First try exact match
      swimmer = phase3_swimmers_by_key[swimmer_key]
      return swimmer['swimmer_id'] if swimmer&.dig('swimmer_id')

      # Build partial key for matching (|LAST|FIRST|YOB)
      partial_key = normalize_to_partial_key(swimmer_key)
      return nil if partial_key.blank?

      # Find swimmers with matching partial key (ignoring gender prefix)
      matching_swimmers = phase3_swimmers_by_partial_key[partial_key] || []

      # Return swimmer_id if exactly one match found
      if matching_swimmers.size == 1
        matching_swimmers.first&.dig('swimmer_id')
      elsif matching_swimmers.size > 1
        # Multiple matches - try to find one with swimmer_id
        with_id = matching_swimmers.find { |s| s['swimmer_id'].to_i.positive? }
        with_id&.dig('swimmer_id')
      end
    end

    # Normalize any key format to |LAST|FIRST|YOB (partial key without gender)
    # Input formats:
    #   - "F|ANTONIOLI|Manuela|1983" -> "|ANTONIOLI|Manuela|1983"
    #   - "|ANGELINI|Giulio|2002" -> "|ANGELINI|Giulio|2002"
    #   - "ANTONIOLI|Manuela|1983" -> "|ANTONIOLI|Manuela|1983"
    #   - "PRESICCE|Edoardo|2004|TeamName" -> "|PRESICCE|Edoardo|2004"
    def normalize_to_partial_key(key)
      return nil if key.blank?

      parts = key.to_s.split('|')
      return nil if parts.size < 3

      # Detect format based on parts
      if parts[0].match?(/\A[MF]?\z/i)
        # Format: G|LAST|FIRST|YOB or |LAST|FIRST|YOB
        last = parts[1]
        first = parts[2]
        yob = parts[3]
      else
        # Format: LAST|FIRST|YOB|Team (no gender prefix)
        last = parts[0]
        first = parts[1]
        yob = parts[2]
      end

      return nil if last.blank? || first.blank? || yob.to_s.strip.empty?

      "|#{last}|#{first}|#{yob}"
    end

    # Find swimmer_id from composite key format (e.g., "M|ROSSI|Mario|1978|TeamName")
    def find_swimmer_id_from_composite_key(composite_key)
      parts = composite_key.split('|')
      return nil if parts.size < 4

      last_name = parts[1]
      first_name = parts[2]
      year = parts[3]

      swimmer_key = "#{last_name}|#{first_name}|#{year}"
      find_swimmer_id_by_key(swimmer_key)
    end

    # Extract season from phase 1 data for category computation
    def extract_season
      return nil unless phase1_data

      season_id = phase1_data.dig('data', 'season_id')
      return nil unless season_id

      GogglesDb::Season.find_by(id: season_id)
    end

    # Register a program in the programs collection
    # Only stores program metadata (headers), NOT results (results stay in temp tables)
    # Groups by program_key (session + event + category + gender)
    def add_to_programs(session_order:, event_key:, event_code:, category:, gender:, meeting_program_id:, relay: false)
      program_key = build_program_key(session_order, event_code, category, gender)

      # Initialize program header if not exists
      unless @programs.key?(program_key)
        @programs[program_key] = {
          'session_order' => session_order.to_i,
          'event_key' => event_key,        # Links to phase4 events[].key
          'event_code' => event_code,      # Human-readable code (e.g., "S4X50MI")
          'category_code' => category,
          'gender_code' => gender,
          'meeting_program_id' => meeting_program_id,
          'relay' => relay,
          'result_count' => 0
        }
      end

      # Increment result count for this program
      @programs[program_key]['result_count'] += 1
    end

    # Write phase5 output JSON file with program groups
    def write_phase5_output!
      Rails.logger.info("[Phase5Populator] Writing phase5 output to #{phase5_output_path}")

      # Convert programs hash to sorted array
      programs_array = @programs.values.sort_by do |prog|
        [prog['session_order'].to_i, prog['event_code'].to_s, prog['category_code'].to_s, prog['gender_code'].to_s]
      end

      output_data = {
        'name' => 'phase5',
        'source_file' => File.basename(source_path),
        'total_programs' => programs_array.size,
        'total_results' => programs_array.sum { |p| p['result_count'] },
        'programs' => programs_array
      }

      # Keeps the '_meta' of the existing file (overwrite snapshot, edit markers, build stamp): atomic write
      existing_meta = existing_phase5_meta
      payload = existing_meta ? { PhaseFileManager::META_KEY => existing_meta }.merge(output_data) : output_data
      PhaseFileManager.new(phase5_output_path).write_payload!(payload)
      Rails.logger.info("[Phase5Populator] Phase5 output written: #{programs_array.size} programs, #{output_data['total_results']} results")
    end

    def existing_phase5_meta
      return nil unless File.exist?(phase5_output_path)

      meta = JSON.parse(File.read(phase5_output_path))[PhaseFileManager::META_KEY]
      meta.is_a?(Hash) && meta.any? ? meta : nil
    rescue JSON::ParserError
      nil
    end

    # Progress updates through the injected sink (see Import::Progress; Null by default)
    def broadcast_progress(message, current, total)
      @progress.call(message, current, total)
    end
  end
end
