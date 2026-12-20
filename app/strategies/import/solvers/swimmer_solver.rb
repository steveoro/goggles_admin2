# frozen_string_literal: true

module Import
  module Solvers
    # SwimmerSolver: builds Phase 3 payload (swimmers and badges)
    #
    # Typical inputs:
    # - LT4: prefer root 'swimmers' dictionary when present (strings or objects)
    # - LT2: fallback scan of sections when LT4 dict missing
    #
    # NOTE:
    # LayoutType is indicative, what really counts is the actual hierarchical structure
    # found in the data file (regardless of specified layout type).
    #
    # Output (phase3 file):
    # {
    #   "_meta": { ... },
    #   "data": {
    #     "season_id": <int>,
    #     "swimmers": [ { "key": "LAST|FIRST|YOB", "last_name": "LAST", "first_name": "FIRST", "year_of_birth": 1970, "gender_type_code": "F", "swimmer_id": 123 } ],
    #     "badges":   [ { "swimmer_key": "...", "team_key": "...", "season_id": 242, "swimmer_id": 123, "team_id": 456, "category_type_id": 789, "badge_id": 999 } ]
    #   }
    # }
    # NOTE: badge_id will be nil for new badges that don't exist in DB yet
    #
    class SwimmerSolver # rubocop:disable Metrics/ClassLength
      def initialize(season:, logger: Rails.logger, categories_cache: nil, progress: Import::Progress.default)
        @season = season
        @logger = logger
        @progress = progress || Import::Progress::Null.new
        @categories_cache = categories_cache || PdfResults::CategoriesCache.cached_for(@season)
      end

      # Build and persist phase3 file
      # opts:
      # - :source_path (String, required)
      # - :lt_format (Integer, 2 or 4)
      # - :phase_path (String, optional custom output path)
      # - :phase1_path (String, optional, for meeting date extraction and category calculation)
      # - :phase2_path (String, optional, for team_id lookups when matching badges)
      #
      def build!(opts = {})
        source_path = opts.fetch(:source_path)
        lt_format = opts.fetch(:lt_format, 2).to_i
        data_hash = JSON.parse(File.read(source_path))

        # Load phase1 and phase2 data for meeting date and team lookups
        phase1_path = opts[:phase1_path] || default_phase_path_for(source_path, 1)
        phase2_path = opts[:phase2_path] || default_phase_path_for(source_path, 2)
        @phase1_data = File.exist?(phase1_path) ? JSON.parse(File.read(phase1_path)) : nil
        @phase2_data = File.exist?(phase2_path) ? JSON.parse(File.read(phase2_path)) : nil
        # (F5, 0.20.36) a team printed two ways is read under its canonical name (DataFix::TeamAliases, in memory)
        data_hash = DataFix::TeamAliases.rewrite(data_hash, DataFix::TeamAliases.aliases(@phase2_data&.dig('data', 'teams')))
        @meeting_roster = nil
        meeting_date = @phase1_data&.dig('data', 'header_date')

        # Initialize CategoriesCache for season-aware category lookups
        @categories_cache ||= PdfResults::CategoriesCache.cached_for(@season)

        swimmers = []
        @built_swimmer_id_by_key = {}
        # Per-build badge bookkeeping: exact key => badge, plus an index of
        # partial-key badges by normalized identity for O(1) add/replace.
        @badges_by_exact_key = {}
        @partial_badge_keys = Hash.new { |h, k| h[k] = [] }

        if data_hash['swimmers'].is_a?(Array) || data_hash['swimmers'].is_a?(Hash)
          total = data_hash['swimmers'].size
          if data_hash['swimmers'].is_a?(Array)
            data_hash['swimmers'].each_with_index do |s, idx|
              l, f, yob, gcode, team_name = extract_swimmer_parts(s)
              broadcast_progress('Map swimmers', idx + 1, total)
              next if l.blank? || f.blank?

              key = build_swimmer_key(gcode, l, f, yob, team_name)
              swimmer_entry = build_swimmer_entry(key, l, f, yob.to_i, gcode, team_name: team_name)
              swimmers << swimmer_entry
              register_built_swimmer_entry(swimmer_entry)
              next if team_name.blank?

              # Use swimmer entry's updated key/gender (may have been populated from DB match)
              add_or_replace_badge(build_badge_entry(swimmer_entry['key'], team_name, swimmer_entry['year_of_birth'],
                                                     swimmer_entry['gender_type_code'], meeting_date,
                                                     swimmer_id: swimmer_entry['swimmer_id']))
            end
          else # Hash dictionary: key => swimmerKey, value => details
            data_hash['swimmers'].each_with_index do |(original_key, v), idx|
              l, f, yob, gcode, team_name = extract_swimmer_parts_from_dict_entry(original_key, v)
              broadcast_progress('Map swimmers', idx + 1, total)
              next if l.blank? || f.blank?

              key = build_swimmer_key(gcode, l, f, yob, team_name)
              swimmer_entry = build_swimmer_entry(key, l, f, yob.to_i, gcode, team_name: team_name)
              swimmers << swimmer_entry
              register_built_swimmer_entry(swimmer_entry)
              next if team_name.to_s.strip.empty?

              # Use swimmer entry's updated key/gender (may have been populated from DB match)
              add_or_replace_badge(build_badge_entry(swimmer_entry['key'], team_name, swimmer_entry['year_of_birth'],
                                                     swimmer_entry['gender_type_code'], meeting_date,
                                                     swimmer_id: swimmer_entry['swimmer_id']))
            end
          end

        elsif data_hash['sections'].is_a?(Array)
          # LT2 fallback: scan sections/rows for swimmers and teams (infer badges)
          total = data_hash['sections'].size
          data_hash['sections'].each_with_index do |sec, sec_idx|
            rows = sec['rows'] || []
            gender_code = normalize_gender_code(sec['fin_sesso'])
            rows.each do |row|
              if row['relay']
                # Extract relay swimmers from swimmer1..swimmer8 fields
                team_name = row['team']
                (1..8).each do |idx|
                  swimmer_name = row["swimmer#{idx}"]
                  break if swimmer_name.blank?

                  yob = row["year_of_birth#{idx}"]
                  gtype = row["gender_type#{idx}"]
                  next if swimmer_name.blank?

                  last, first, = Import::SwimmerNameSplitter.split_complete_name(swimmer_name)
                  next if last.blank? || first.blank?

                  gcode = normalize_gender_code(gtype)
                  key = build_swimmer_key(gcode, last, first, yob, team_name)

                  swimmer_entry = build_swimmer_entry(key, last, first, yob.to_i, gcode, team_name: team_name)
                  swimmers << swimmer_entry
                  register_built_swimmer_entry(swimmer_entry)
                  next if team_name.to_s.strip.empty?

                  # Use swimmer entry's updated key/gender (may have been populated from DB match)
                  add_or_replace_badge(build_badge_entry(swimmer_entry['key'], team_name, swimmer_entry['year_of_birth'],
                                                         swimmer_entry['gender_type_code'], meeting_date,
                                                         swimmer_id: swimmer_entry['swimmer_id']))
                end
              else
                # Individual result row
                l, f, yob = extract_name_yob_from_row(row)
                next if l.blank? || f.blank?

                gcode = gender_code || normalize_gender_code(row['gender'] || row['gender_type'] || row['gender_type_code'] || row['sex'])
                team_name = row['team']
                key = build_swimmer_key(gcode, l, f, yob, team_name)
                swimmer_entry = build_swimmer_entry(key, l, f, yob.to_i, gcode, team_name: team_name)
                swimmers << swimmer_entry
                register_built_swimmer_entry(swimmer_entry)
                next if team_name.to_s.strip.empty?

                # Use swimmer entry's updated key/gender (may have been populated from DB match)
                add_or_replace_badge(build_badge_entry(swimmer_entry['key'], team_name, swimmer_entry['year_of_birth'],
                                                       swimmer_entry['gender_type_code'], meeting_date,
                                                       swimmer_id: swimmer_entry['swimmer_id']))
              end
            end
            broadcast_progress('Collect swimmers from sections', sec_idx + 1, total)
          end
        else
          @logger.info('[SwimmerSolver] No LT4 swimmers dict and no LT2 sections found')
        end

        swimmers = swimmers.uniq { |h| h['key'] }
        release_shared_swimmer_ids!(swimmers)

        # Deduplicate badges: when both partial-key (|LAST|FIRST|YOB) and full-key (F|LAST|FIRST|YOB)
        # badges exist for the same swimmer+team+season, keep only the full-key one to prevent
        # duplicate badge commits (same swimmer_id+team_id+season_id would fail unique constraint)
        deduplicated_badges = deduplicate_badges(@badges_by_exact_key.values)

        payload = {
          'season_id' => @season.id,
          'swimmers' => swimmers.sort_by { |h| h['key'] },
          'badges' => deduplicated_badges.sort_by { |h| h['swimmer_key'] }
        }

        phase_path = opts[:phase_path] || default_phase_path_for(source_path, 3)
        pfm = PhaseFileManager.new(phase_path)
        meta = {
          'generator' => self.class.name,
          'source_path' => source_path,
          'generated_at' => Time.now.utc.iso8601,
          'season_id' => @season.id,
          'layoutType' => lt_format,
          'phase' => 3,
          'parent_checksum' => pfm.checksum(source_path)
        }
        pfm.write!(data: payload, meta: meta)
      end

      # Loads the Phase 1 / Phase 2 context used by #re_resolve_entry (parsed phase files, '_meta' + 'data').
      def prepare_context!(phase1_payload:, phase2_payload:)
        @phase1_data = phase1_payload.presence
        @phase2_data = phase2_payload.presence
        @built_swimmer_id_by_key = {}
        @meeting_roster = nil
        self
      end

      # Re-resolves ONE existing Phase 3 swimmer entry against the current DB (DataFix::Pipeline#refresh_new_entities!,
      # after other commits created swimmers): same matching as the build (call #prepare_context! first).
      # Returns the fresh entry, or nil when the entry lacks a name.
      def re_resolve_entry(swimmer)
        return nil if swimmer['last_name'].blank? && swimmer['complete_name'].blank?

        team_name = swimmer['key'].to_s.split('|')[4].presence
        build_swimmer_entry(swimmer['key'], swimmer['last_name'], swimmer['first_name'], swimmer['year_of_birth'],
                            swimmer['gender_type_code'], team_name:)
      end

      private

      def default_phase_path_for(source_path, phase_num)
        dir = File.dirname(source_path)
        base = File.basename(source_path, File.extname(source_path))
        File.join(dir, "#{base}-phase#{phase_num}.json")
      end

      # Accepts string (e.g., "F|LAST|FIRST|YYYY|TEAM") or hash-like objects
      def extract_swimmer_parts(s) # rubocop:disable Naming/MethodParameterName
        if s.is_a?(String)
          gcode, last, first, yob, team = parse_swimmer_identity_key(s)
          last, first, = Import::SwimmerNameSplitter.resolve_parts(
            last_name: last,
            first_name: first,
            complete_name: [last, first].compact.join(' ')
          )
          return [last, first, yob, normalize_gender_code(gcode), team]
        elsif s.is_a?(Hash)
          last, first, = Import::SwimmerNameSplitter.resolve_parts(
            last_name: s['last_name'],
            first_name: s['first_name'],
            complete_name: s['complete_name']
          )
          return [last, first, s['year_of_birth'], normalize_gender_code(s['gender']), s['team']]
        end
        [nil, nil, nil, nil, nil]
      end

      # Extract swimmer identity from LT4 dictionary entries where key can carry
      # canonical data like: GENDER|LAST|FIRST|YOB|TEAM.
      # Value hashes may only include complete_name/year/gender_type in some sources.
      def extract_swimmer_parts_from_dict_entry(original_key, details)
        details = extract_swimmer_details(details)

        key_gcode, key_last, key_first, key_yob, key_team = parse_swimmer_identity_key(original_key)
        resolved_last, resolved_first, = resolve_swimmer_name_parts(details, key_last, key_first)

        [
          resolved_last,
          resolved_first,
          details['year_of_birth'].presence || key_yob,
          details['gender_type_code'] || key_gcode,
          details['team_name'] || key_team
        ]
      end

      def extract_swimmer_details(raw_details)
        details = raw_details || {}
        {
          'last_name' => safe_str(fetch_first_present(details, 'last_name', 'lastName')),
          'first_name' => safe_str(fetch_first_present(details, 'first_name', 'firstName')),
          'year_of_birth' => fetch_first_present(details, 'year_of_birth', 'year'),
          'gender_type_code' => normalize_gender_code(fetch_first_present(details, 'gender', 'gender_type', 'gender_type_code')),
          'team_name' => safe_str(fetch_first_present(details, 'team', 'team_name')),
          'complete_name' => fetch_first_present(details, 'complete_name', 'completeName')
        }
      end

      def resolve_swimmer_name_parts(details, key_last, key_first)
        resolved_last_name = details['last_name'] || key_last
        resolved_first_name = details['first_name'] || key_first
        full_name = details['complete_name'] || [resolved_last_name, resolved_first_name].compact.join(' ')

        Import::SwimmerNameSplitter.resolve_parts(
          last_name: resolved_last_name,
          first_name: resolved_first_name,
          complete_name: full_name
        )
      end

      # Parse key formats:
      # - GENDER|LAST|FIRST|YOB|TEAM
      # - |LAST|FIRST|YOB|TEAM
      # - LAST|FIRST|YOB|TEAM
      def parse_swimmer_identity_key(swimmer_key)
        parts = swimmer_key.to_s.split('|')
        return [nil, nil, nil, nil, nil] if parts.empty?

        if parts[0].to_s.match?(/\A[MF]\z/i)
          build_swimmer_key_parts(parts, start_index: 1, gender_code: normalize_gender_code(parts[0]))
        elsif parts[0].blank?
          build_swimmer_key_parts(parts, start_index: 1)
        else
          build_swimmer_key_parts(parts, start_index: 0)
        end
      end

      def build_swimmer_key_parts(parts, start_index:, gender_code: nil)
        [
          gender_code,
          safe_str(parts[start_index]),
          safe_str(parts[start_index + 1]),
          safe_str(parts[start_index + 2]),
          safe_str(parts[(start_index + 3)..]&.join('|'))
        ]
      end

      def build_swimmer_key(gender_code, last_name, first_name, year_of_birth, team_name = nil)
        key = gender_code.present? ? "#{gender_code}|#{last_name}|#{first_name}|#{year_of_birth}" : "|#{last_name}|#{first_name}|#{year_of_birth}"
        team_name.present? ? "#{key}|#{team_name}" : key
      end

      def fetch_first_present(hash, *keys)
        keys.each do |key|
          value = hash[key]
          return value if value.present?
        end
        nil
      end

      def normalize_gender_code(code)
        up = code.to_s.upcase
        return 'M' if up.start_with?('M')
        return 'F' if up.start_with?('F')

        nil
      end

      # Extracts [last_name, first_name, year_of_birth] from a LT2 row.
      # Prefers explicit fields; falls back to parsing 'swimmer' when necessary.
      def extract_name_yob_from_row(row)
        last = row['last_name'] || row['cognome']
        first = row['first_name'] || row['nome']
        yob = row['year_of_birth'] || row['anno'] || row['yob'] || row['year']
        return [safe_str(last), safe_str(first), yob.to_i] if last.present? && first.present?

        # Fallbacks: try to parse combined swimmer field like "LAST FIRST"
        # ('name' is the standard field used by crawler-produced LT2 rows)
        combined = row['swimmer'] || row['atleta'] || row['name']
        if combined.present?
          split_last, split_first, = Import::SwimmerNameSplitter.split_complete_name(combined)
          last ||= split_last
          first ||= split_first
        end
        [safe_str(last), safe_str(first), yob.to_i]
      end

      def safe_str(s) # rubocop:disable Naming/MethodParameterName
        return nil if s.nil?

        s.to_s.strip.presence
      end

      # Build a swimmer entry with fuzzy matches and auto-assignment
      # key: immutable reference key (LAST|FIRST|YOB)
      # last_name, first_name, year_of_birth, gender_type_code: swimmer attributes
      # Also computes individual category_type using CategoryComputer
      def build_swimmer_entry(key, last_name, first_name, year_of_birth, gender_type_code, team_name: nil)
        complete_name = "#{last_name} #{first_name}".strip
        search_name = normalize_swimmer_name(complete_name)
        search_last = normalize_swimmer_name(last_name)
        entry = {
          'key' => key,
          'last_name' => last_name,
          'first_name' => first_name,
          'year_of_birth' => year_of_birth,
          'gender_type_code' => gender_type_code,
          'complete_name' => complete_name,
          'swimmer_id' => nil,
          'category_type_id' => nil,
          'category_type_code' => nil
        }

        # Compute category_type if we have all required data
        meeting_date = @phase1_data&.dig('data', 'header_date')
        if year_of_birth.present? && gender_type_code.present? && meeting_date.present? && @categories_cache
          category_type_id, category_type_code = Import::CategoryComputer.compute_category(
            year_of_birth: year_of_birth,
            gender_code: gender_type_code,
            meeting_date: meeting_date,
            season: @season,
            categories_cache: @categories_cache
          )
          entry['category_type_id'] = category_type_id
          entry['category_type_code'] = category_type_code

          if category_type_id
            @logger&.info("[SwimmerSolver] Swimmer '#{key}' -> category #{category_type_code} (ID: #{category_type_id})")
          else
            @logger&.warn("[SwimmerSolver] Could not resolve category for '#{key}' (YOB: #{year_of_birth}, gender: #{gender_type_code})")
          end
        end

        # Meeting roster first (Import::Solvers::MeetingRoster): one hit among the swimmers of this meeting (else of the
        # row's team) binds the row with the DB name and gender, without fuzzy search; several hits or a gender
        # conflict send it to review (below).
        row_team_id = find_team_id_by_key(team_name) if team_name.present?
        roster = meeting_roster.resolve(name: complete_name, year_of_birth:, gender_code: gender_type_code, team_id: row_team_id)
        return apply_roster_binding!(entry, roster, key, row_team_id) if roster.bound?

        # Find fuzzy matches using CmdFindDbEntity with FuzzySwimmer
        matches = find_swimmer_matches(search_name, year_of_birth, search_last, gender_type_code)
        entry['fuzzy_matches'] = matches
        entry['gender_guessed'] = false
        entry['similar_on_team'] = false

        # Store top match percentage for filtering (0 if no matches)
        entry['match_percentage'] = matches.first&.dig('percentage') || 0.0

        # Team cross-reference: check if a similar swimmer already exists on the same team
        team_id_for_xref = team_name.present? ? find_team_id_by_key(team_name) : nil
        if team_id_for_xref.to_i.positive?
          cross_ref = find_teammates_with_similar_name(complete_name, year_of_birth, gender_type_code, team_id_for_xref)
          if cross_ref['has_similar']
            entry['similar_on_team'] = true
            entry['team_cross_ref'] = cross_ref
            # Merge cross-ref candidates into fuzzy_matches, sorted by weight.
            # Cross-ref candidates keep their "(Same team)" label but don't override
            # higher-scoring fuzzy matches for auto-assignment.
            current_matches = entry['fuzzy_matches'] || []
            cross_ref_ids = cross_ref['candidates'].to_set { |c| c['id'] }
            current_matches.each do |m|
              next unless cross_ref_ids.include?(m['id'])

              # Update existing match with cross-ref label and flag
              xref_candidate = cross_ref['candidates'].find { |c| c['id'] == m['id'] }
              m['display_label'] = xref_candidate['display_label'] if xref_candidate
              m['from_team_cross_ref'] = true
            end
            # Add truly new candidates (not already in fuzzy_matches)
            existing_ids = current_matches.filter_map { |m| m['id'] }.to_set
            new_candidates = cross_ref['candidates'].reject { |c| existing_ids.include?(c['id']) }
            entry['fuzzy_matches'] = (current_matches + new_candidates).sort_by { |m| -(m['weight'] || 0) }
          end
        end

        # Re-weight matches using team correlation: boost candidates whose badge team
        # is a 100% Phase 2 match, demote candidates with badges but no Phase 2 team match
        current_matches = entry['fuzzy_matches'] || []
        if current_matches.size > 1 && team_name.present?
          target_team_id = find_team_id_by_key(team_name)
          current_matches.each do |m|
            badges = m['badges'] || []
            next if badges.empty?

            has_matching_team = badges.any? { |b| b['team_id'] == target_team_id }
            has_any_p2_match = badges.any? { |b| b['phase2_match'] }
            if has_matching_team
              m['weight'] = [(m['weight'] + 0.05).round(3), 1.0].min
              m['team_match'] = true
            elsif !has_any_p2_match
              m['weight'] = [(m['weight'] - 0.05).round(3), 0.0].max
            end
            m['percentage'] = (m['weight'] * 100).round(1)
          end
          entry['fuzzy_matches'] = current_matches.sort_by { |m| [m['team_match'] ? 0 : 1, -(m['weight'] || 0)] }
          entry['match_percentage'] = entry['fuzzy_matches'].first&.dig('percentage') || 0.0
        end
        return apply_roster_conflict!(entry, roster, key) if roster.ambiguous?

        # Handle gender-unknown swimmers: only accept very high confidence matches (>=90%)
        # to infer gender safely. Lower matches could be wrong-gender swimmers with similar names.
        if gender_type_code.blank?
          top_match = gender_inference_match(entry['fuzzy_matches'], matches, team_name)
          if top_match && top_match['percentage'] >= 90.0 && top_match['gender_type_code'].present?
            # High confidence match - safe to infer gender
            entry['gender_type_code'] = top_match['gender_type_code']
            entry['gender_guessed'] = true
            entry['swimmer_id'] = top_match['id']
            entry['complete_name'] = top_match['complete_name']
            entry['last_name'] = top_match['last_name']
            entry['first_name'] = top_match['first_name']

            # Update key to include the discovered gender prefix
            entry['key'] = rebuild_key_with_gender(entry['key'], entry['gender_type_code'])

            # Recompute category now that we have gender
            meeting_date = @phase1_data&.dig('data', 'header_date')
            if year_of_birth.present? && meeting_date.present? && @categories_cache
              cat_id, cat_code = Import::CategoryComputer.compute_category(
                year_of_birth: year_of_birth,
                gender_code: entry['gender_type_code'],
                meeting_date: meeting_date,
                season: @season,
                categories_cache: @categories_cache
              )
              entry['category_type_id'] = cat_id
              entry['category_type_code'] = cat_code
            end

            # Force match_percentage below 90 so it appears in "needs review" filter
            entry['match_percentage'] = 89.9
            @logger&.info("[SwimmerSolver] Gender guessed for '#{key}' -> #{entry['gender_type_code']} " \
                          "from match ID #{top_match['id']} (#{top_match['percentage']}%)")
          else
            # No high-confidence match - leave unmatched for manual review
            @logger&.info("[SwimmerSolver] No high-confidence match for '#{key}' (gender unknown) - requires manual review")
          end
          return entry
        end

        # Auto-assign top match if confidence >= 60% (lower threshold for more auto-matching)
        # Use refreshed fuzzy_matches (may include cross-ref candidates)
        # Priority: team_match = true > no badge in current season > wrong team
        current_matches = entry['fuzzy_matches'] || []
        if current_matches.present? && auto_assignable?(current_matches.first, complete_name)
          target_team_id = team_name.present? ? find_team_id_by_key(team_name) : nil
          chosen_match = choose_best_match_by_team(current_matches, target_team_id)

          if chosen_match != current_matches.first
            # Secondary match was chosen due to team priority
            entry['auto_assigned_from_secondary_match'] = true
            entry['team_mismatch_warning'] = true if chosen_match['team_match'] != true
            @logger&.info("[SwimmerSolver] Chose secondary match ID #{chosen_match['id']} over top match ID #{current_matches.first['id']} due to team priority")
          end

          entry['swimmer_id'] = chosen_match['id']
          entry['complete_name'] = chosen_match['complete_name']
          entry['last_name'] = chosen_match['last_name']
          entry['first_name'] = chosen_match['first_name']

          # Populate year_of_birth from the matched swimmer when it was zero
          if entry['year_of_birth'].to_i.zero? && chosen_match['year_of_birth'].present?
            entry['year_of_birth'] = chosen_match['year_of_birth']

            # Key remains immutable — YOB is stored as a separate field

            # Recompute category with the discovered year_of_birth
            meeting_date = @phase1_data&.dig('data', 'header_date')
            if meeting_date.present? && @categories_cache
              cat_id, cat_code = Import::CategoryComputer.compute_category(
                year_of_birth: chosen_match['year_of_birth'],
                gender_code: entry['gender_type_code'],
                meeting_date: meeting_date,
                season: @season,
                categories_cache: @categories_cache
              )
              entry['category_type_id'] = cat_id
              entry['category_type_code'] = cat_code
            end

            @logger&.info("[SwimmerSolver] Year of birth populated from match for '#{key}' -> " \
                          "#{chosen_match['year_of_birth']} from match ID #{chosen_match['id']}")
          end

          @logger&.info("[SwimmerSolver] Auto-assigned swimmer '#{key}' -> ID #{chosen_match['id']} (#{(chosen_match['weight'] * 100).round(1)}%)")
        end

        # Post-assignment filter: remove cross-ref candidates that match the assigned swimmer_id.
        # If no alternative candidates remain, clear the similar_on_team warning.
        if entry['swimmer_id'].present? && entry['similar_on_team'] && entry['team_cross_ref']
          alt_candidates = entry['team_cross_ref']['candidates'].reject { |c| c['id'] == entry['swimmer_id'] }
          if alt_candidates.empty?
            entry['similar_on_team'] = false
            entry.delete('team_cross_ref')
            @logger&.info("[SwimmerSolver] Cleared similar_on_team for '#{key}' (only self-match in cross-ref)")
          else
            entry['team_cross_ref']['candidates'] = alt_candidates
          end
        end

        entry
      end

      # Find potential swimmer matches using GogglesDb fuzzy finder with Jaro-Winkler distance
      # Returns array of hashes with swimmer data sorted by match weight
      # Implements fallback matching by last_name + gender + year_of_birth when no matches found
      def find_swimmer_matches(complete_name, year_of_birth, _last_name = nil, gender_code = nil)
        return [] if complete_name.blank?

        # Build search terms — skip year_of_birth when zero/blank so it doesn't act as
        # an exact-match filter that excludes all candidates.
        search_terms = { complete_name: complete_name.to_s.strip }
        search_terms[:year_of_birth] = year_of_birth.to_i if year_of_birth.to_i.positive?

        # Primary search: Use CmdFindDbEntity with FuzzySwimmer strategy (full name)
        cmd = GogglesDb::CmdFindDbEntity.call(GogglesDb::Swimmer, search_terms)

        # Extract matches (sorted by weight descending)
        matches = cmd.matches.respond_to?(:map) ? cmd.matches : []

        # Fallback: If no matches found, try with a more permissive bias (0.80) which should be
        # enough for a last name only match.
        if matches.empty?
          @logger&.info("[SwimmerSolver] No matches for '#{complete_name}', trying fallback with lower bias")
          fallback_cmd = GogglesDb::CmdFindDbEntity.call(
            GogglesDb::Swimmer, search_terms,
            0.80 # More permissive bias for fallback matching (default is 0.89)
          )

          fallback_matches = fallback_cmd.matches.respond_to?(:map) ? fallback_cmd.matches : []
          # Filter by gender if available to reduce false positives
          if gender_code.present?
            gender_type = gender_type_by_code(gender_code)
            fallback_matches = fallback_matches.select { |m| m.candidate.gender_type_id == gender_type&.id } if gender_type
          end

          matches = fallback_matches.take(5) # Limit to top 5 fallback matches
          @logger&.info("[SwimmerSolver] Fallback found #{matches.size} matches")
        end

        # TODO: Fallback #2: we could try to do a 3rd run, using just the last_name parameter, but this
        # implies ranking any possible resulting match very low (red in color)

        # Batch-load badges for all candidate swimmer IDs to avoid N+1 queries
        candidate_ids = matches.filter_map { |m| m.candidate.id }.uniq
        badges_by_swimmer = if candidate_ids.any?
                              GogglesDb::Badge.where(swimmer_id: candidate_ids, season_id: recent_season_ids)
                                              .includes(:team)
                                              .group_by(&:swimmer_id)
                            else
                              {}
                            end
        p2_team_lookup = phase2_team_lookup_by_id

        # Convert all matches to our format with color-coded display labels
        matches.map do |match_struct| # rubocop:disable Metrics/BlockLength
          swimmer = match_struct.candidate
          weight = match_struct.weight.round(3)
          percentage = (weight * 100).round(1)

          # Color coding based on match percentage
          color_class = case percentage
                        when 90..100 then 'success' # Green - excellent match
                        when 70...90 then 'warning' # Yellow - acceptable/good match
                        when 50...70 then 'danger'  # Red - questionable match
                          # else: no badge pill for very poor match
                        end

          # Enrich with badge/team data from recent seasons
          swimmer_badges = badges_by_swimmer[swimmer.id] || []
          badge_entries = swimmer_badges.map do |badge|
            team = badge.team
            p2_info = p2_team_lookup[badge.team_id]
            {
              'team_id' => badge.team_id,
              'team_name' => team&.editable_name || team&.name,
              'season_id' => badge.season_id,
              'badge_id' => badge.id,
              'phase2_match' => p2_info.present?,
              'phase2_match_percentage' => p2_info&.dig('match_percentage')
            }
          end

          # Build display label with team info
          team_suffix = if badge_entries.any?
                          team_names = badge_entries.filter_map { |b| b['team_name'] }.uniq.first(2)
                          p2_match = badge_entries.any? { |b| b['phase2_match'] }
                          marker = p2_match ? ' *' : ''
                          " [#{team_names.join(', ')}#{marker}]"
                        else
                          ''
                        end

          {
            'id' => swimmer.id,
            'complete_name' => swimmer.complete_name,
            'last_name' => swimmer.last_name,
            'first_name' => swimmer.first_name,
            'year_of_birth' => swimmer.year_of_birth,
            'gender_type_code' => gender_type_code_of(swimmer),
            'weight' => weight,
            'percentage' => percentage,
            'color_class' => color_class,
            'badges' => badge_entries,
            'display_label' => "#{swimmer.complete_name} (#{swimmer.year_of_birth}, ID: #{swimmer.id}, match: #{percentage}%)#{team_suffix}"
          }
        end
      rescue StandardError => e
        @logger&.warn("[SwimmerSolver] Error finding swimmer matches for '#{complete_name}': #{e.message}")
        []
      end

      # Determine if top match is good enough for auto-assignment
      # Auto-assigns if weight >= 0.60 (60% confidence threshold - lowered to accept more matches)
      def auto_assignable?(match, _search_name)
        return false if match.blank?

        weight = match['weight'].to_f
        weight >= 0.60
      end

      # Choose best match by team priority: team_match = true > no badge in current season > wrong team
      def choose_best_match_by_team(matches, target_team_id)
        return matches.first if matches.empty? || target_team_id.nil?

        # Categorize matches by team relationship
        team_match = matches.find { |m| m['team_match'] == true }
        no_badge_match = matches.find { |m| (m['badges'] || []).empty? }

        # Priority: team_match > no_badge > wrong_team
        return team_match if team_match
        return no_badge_match if no_badge_match

        matches.first
      end

      # The match a gender-less row takes its gender from: among the matches of 90% or more with a gender (team
      # cross-reference candidates and team re-weighting included), the team-priority choice of the gendered path
      # (#choose_best_match_by_team); without any, the top fuzzy match (as before).
      def gender_inference_match(current_matches, raw_matches, team_name)
        confident = Array(current_matches).select { |match| match['percentage'].to_f >= 90.0 && match['gender_type_code'].present? }
        return raw_matches.first if confident.empty?

        choose_best_match_by_team(confident, (find_team_id_by_key(team_name) if team_name.present?))
      end

      # == Meeting roster (Import::Solvers::MeetingRoster)

      def meeting_roster
        @meeting_roster ||= MeetingRoster.new(meeting_id: phase1_meeting_id, team_badges: ->(team_id) { teammate_badges_for(team_id) })
      end

      # The DB meeting of the import (Phase 1 'id'; nil for a meeting still to create).
      def phase1_meeting_id
        @phase1_data&.dig('data', 'id') || @phase1_data&.dig('data', 'meeting_id')
      end

      # Binds +entry+ to the swimmer of a bound roster result: DB id, names and gender, 'match_kind' 'meeting_roster'
      # ('roster_net': 'meeting' | 'team'). Not a guess, so no forced review. A printed name cut short is flagged
      # ('name_cut_in_source', 'source_name': the printed name). The key keeps the printed name (Phase 4/5 look the
      # rows up by it); a gender the source did not print is added to it, as for a guessed gender, and the category
      # follows it. The team cross-reference still runs (on the DB name), so that a similar teammate (a likely DB
      # duplicate) keeps its 'similar_on_team' hint and its place in the matches.
      def apply_roster_binding!(entry, roster, key, team_id)
        swimmer = roster.candidate
        printed_name = entry['complete_name']
        entry.merge!('swimmer_id' => swimmer.id, 'complete_name' => swimmer.complete_name, 'last_name' => swimmer.last_name,
                     'first_name' => swimmer.first_name, 'match_kind' => 'meeting_roster', 'roster_net' => roster.net.to_s,
                     'name_cut_in_source' => roster.name_cut?, 'match_percentage' => 100.0, 'fuzzy_matches' => roster_matches(roster),
                     'gender_guessed' => false, 'similar_on_team' => false)
        entry['source_name'] = printed_name if roster.name_cut?
        adopt_roster_gender!(entry, swimmer.gender_code) if entry['gender_type_code'].blank?
        flag_similar_teammates!(entry, team_id)
        @logger&.info("[SwimmerSolver] Roster (#{roster.net}) bound '#{key}' -> ID #{swimmer.id} (#{swimmer.complete_name})" \
                      "#{' - name cut in source' if roster.name_cut?}")
        entry
      end

      # Team cross-reference of a roster-bound +entry+: other teammates with a similar name (not the bound swimmer).
      def flag_similar_teammates!(entry, team_id)
        return unless team_id.to_i.positive?

        cross_ref = find_teammates_with_similar_name(entry['complete_name'], entry['year_of_birth'], entry['gender_type_code'], team_id)
        others = cross_ref['candidates'].reject { |candidate| candidate['id'] == entry['swimmer_id'] }
        return if others.empty?

        entry['similar_on_team'] = true
        entry['team_cross_ref'] = cross_ref.merge('candidates' => others)
        entry['fuzzy_matches'] += others
      end

      def adopt_roster_gender!(entry, gender_code)
        return if gender_code.blank?

        entry['gender_type_code'] = gender_code
        entry['key'] = rebuild_key_with_gender(entry['key'], gender_code)
        meeting_date = @phase1_data&.dig('data', 'header_date')
        return unless entry['year_of_birth'].to_i.positive? && meeting_date.present? && @categories_cache

        entry['category_type_id'], entry['category_type_code'] = Import::CategoryComputer.compute_category(
          year_of_birth: entry['year_of_birth'], gender_code:, meeting_date:, season: @season, categories_cache: @categories_cache
        )
      end

      # Several roster hits, or one of the other gender: not assigned (review), the hits listed first among the fuzzy
      # matches; 'roster_conflict': 'several' | 'gender'.
      def apply_roster_conflict!(entry, roster, key)
        hit_ids = roster.hits.to_set { |hit| hit.candidate.id }
        entry['fuzzy_matches'] = roster_matches(roster) + Array(entry['fuzzy_matches']).reject { |match| hit_ids.include?(match['id']) }
        entry['roster_net'] = roster.net.to_s
        entry['roster_conflict'] = roster.conflict.to_s
        @logger&.info("[SwimmerSolver] Roster (#{roster.net}) conflict '#{roster.conflict}' for '#{key}': IDs #{hit_ids.to_a.join(', ')}")
        entry
      end

      # One existing swimmer for one source swimmer (DataFix::SharedSwimmerIds, meeting 20158): when an id went to
      # several swimmers of the source (twins of one team, homonyms on two teams, a loose fuzzy match), the best entry
      # keeps it (bound by the meeting roster, then the highest match, then a badge on its own team, then the source
      # order) and every entry that is not the same swimmer is released for review (#release_shared_swimmer_id!).
      # A roster-bound entry is never released.
      def release_shared_swimmer_ids!(swimmers)
        team_ids = DataFix::SharedSwimmerIds.team_ids_for(Array(@phase2_data&.dig('data', 'teams')))
        DataFix::SharedSwimmerIds.groups(swimmers, team_ids:).each do |swimmer_id, entries|
          kept, = entries.each_with_index.min_by do |entry, index|
            [entry['match_kind'] == 'meeting_roster' ? 0 : 1, -entry['match_percentage'].to_f, team_match?(entry) ? 0 : 1, index]
          end
          entries.each do |entry|
            next if entry.equal?(kept) || entry['match_kind'] == 'meeting_roster' ||
                    DataFix::SharedSwimmerIds.same_swimmer?(kept['key'], entry['key'], team_ids:)

            release_shared_swimmer_id!(entry, kept['key'])
            @logger&.info("[SwimmerSolver] Released ID #{swimmer_id} from '#{entry['key']}': kept by '#{kept['key']}' (another swimmer)")
          end
        end
      end

      # True when the fuzzy match of the entry's swimmer holds a badge on the entry's team.
      def team_match?(entry)
        Array(entry['fuzzy_matches']).find { |match| match['id'] == entry['swimmer_id'] }&.dig('team_match') == true
      end

      # Unbinds +entry+: no id, the printed names back (an automatic match replaced them with the DB swimmer's),
      # 'shared_id_released' => the key that kept the id (fuzzy matches kept: the card lists them for review). Its
      # badges lose the swimmer, the existing badge and its number.
      def release_shared_swimmer_id!(entry, kept_key)
        _gender, last_name, first_name, = parse_swimmer_identity_key(entry['key'])
        entry.merge!('swimmer_id' => nil, 'last_name' => last_name, 'first_name' => first_name,
                     'complete_name' => "#{last_name} #{first_name}".strip, 'shared_id_released' => kept_key)
        @badges_by_exact_key.each_value do |badge|
          next unless DataFix::SwimmerKey.swimmer_key_match?(badge['swimmer_key'], entry['key'], nil)

          badge.merge!('swimmer_id' => nil, 'badge_id' => nil, 'number' => '?')
        end
      end

      # The roster hits in the fuzzy match format (select of the review card).
      def roster_matches(roster)
        source = roster.net == :meeting ? 'This meeting' : 'Same team'
        roster.hits.map do |hit|
          swimmer = hit.candidate
          note = hit.name_match == :prefix ? ', name cut in source' : ''
          {
            'id' => swimmer.id, 'complete_name' => swimmer.complete_name, 'last_name' => swimmer.last_name,
            'first_name' => swimmer.first_name, 'year_of_birth' => swimmer.year_of_birth, 'gender_type_code' => swimmer.gender_code,
            'weight' => 1.0, 'percentage' => 100.0, 'color_class' => roster.bound? ? 'success' : 'warning',
            'from_meeting_roster' => true, 'name_match' => hit.name_match.to_s,
            'display_label' => "(#{source}) #{swimmer.complete_name} (#{swimmer.year_of_birth}, #{swimmer.gender_code}, ID: #{swimmer.id}#{note})"
          }
        end
      end

      # Normalize swimmer names for matching: remove accents, unify apostrophes and extra spaces
      def normalize_swimmer_name(name)
        base = name.to_s.strip
        return '' if base.empty?

        normalized = I18n.transliterate(base)
        normalized.gsub(/[`’]/, "'").squeeze(' ').upcase
      end

      # Find swimmers on the same team with similar names using Jaro-Winkler distance.
      # This catches cases like "NUGNES GILEMMA" vs "NUNES GILEMMA" on the same team.
      #
      # Returns a hash: { 'has_similar' => bool, 'candidates' => [...] }
      # Each candidate has the same format as fuzzy_matches entries plus 'from_team_cross_ref' flag.
      #
      def find_teammates_with_similar_name(complete_name, year_of_birth, gender_type_code, team_id)
        result = { 'has_similar' => false, 'candidates' => [] }
        return result if complete_name.blank? || team_id.to_i.zero?

        # Query all badges for this team in the current + previous season (limit 2)
        # to catch swimmers registered last season but not yet in the current one.
        # Memoized per team_id: swimmers of the same team reuse the same badge set.
        teammate_badges = teammate_badges_for(team_id)
        return result if teammate_badges.empty?

        metric = GogglesDb::DbFinders::BaseStrategy::METRIC
        normalized_search = normalize_swimmer_name(complete_name).downcase

        candidates = []
        teammate_badges.each do |badge|
          swimmer = badge.swimmer
          next if swimmer.nil?
          # Filter by YOB and gender if available
          next if year_of_birth.to_i.positive? && swimmer.year_of_birth != year_of_birth.to_i
          next if gender_type_code.present? && gender_type_code_of(swimmer) != gender_type_code

          normalized_candidate = normalize_swimmer_name(swimmer.complete_name).downcase
          similarity = metric.getDistance(normalized_search, normalized_candidate)

          # Accept candidates with similarity >= 0.85 (catches typos/spacing differences
          # while filtering out false positives with unrelated names)
          # Skip perfect matches (already handled by standard fuzzy matching)
          next if similarity < 0.85 || similarity >= 1.0

          percentage = (similarity * 100).round(1)
          color_class = case percentage
                        when 90..100 then 'success'
                        when 70...90 then 'warning'
                        when 50...70 then 'danger'
                        end
          candidates << {
            'id' => swimmer.id,
            'complete_name' => swimmer.complete_name,
            'last_name' => swimmer.last_name,
            'first_name' => swimmer.first_name,
            'year_of_birth' => swimmer.year_of_birth,
            'gender_type_code' => gender_type_code_of(swimmer),
            'weight' => similarity.round(3),
            'percentage' => percentage,
            'color_class' => color_class,
            'display_label' => "(Same team) #{swimmer.complete_name} (#{swimmer.year_of_birth}, ID: #{swimmer.id}, match: #{percentage}%)",
            'from_team_cross_ref' => true,
            'matching_team_id' => team_id.to_i
          }
        end

        # Deduplicate by swimmer ID (a swimmer with badges in multiple seasons
        # would otherwise appear multiple times). Keep the highest-weight entry.
        candidates = candidates.sort_by { |c| -c['weight'] }
                               .uniq { |c| c['id'] }
        if candidates.any?
          result['has_similar'] = true
          result['candidates'] = candidates
          @logger&.info("[SwimmerSolver] Team cross-ref found #{candidates.size} similar teammate(s) for '#{complete_name}': " \
                        "#{candidates.map { |c| "#{c['complete_name']} (#{c['percentage']}%)" }.join(', ')}")
        end

        result
      rescue StandardError => e
        @logger&.warn("[SwimmerSolver] Error in team cross-ref for '#{complete_name}': #{e.message}")
        result
      end

      # Return an array of season IDs for the current season and the N-1 preceding seasons
      # of the same season_type (e.g., FIN Master). Used to broaden badge searches.
      def recent_season_ids(limit: 2)
        @recent_season_ids_cache ||= {}
        @recent_season_ids_cache[limit] ||= GogglesDb::Season
                                            .where(season_type_id: @season.season_type_id)
                                            .where(seasons: { id: ..@season.id })
                                            .order('seasons.id DESC')
                                            .limit(limit)
                                            .pluck(:id)
      end

      # Build a badge entry using category data from swimmer entry when available.
      # Also attempts to match existing badge in DB if all required keys are available.
      # Returns hash with swimmer_key, team_key, season_id, category_type_id, category_type_code,
      # badge number and badge_id (if matched).
      #
      # NOTE: Category data is now computed at swimmer level, so we reuse it from there.
      def build_badge_entry(swimmer_key, team_key, year_of_birth, gender_code, meeting_date, swimmer_id: nil)
        # Resolve swimmer_id and team_id from phase data
        swimmer_id = swimmer_id.to_i.positive? ? swimmer_id.to_i : find_swimmer_id_by_key(swimmer_key)
        team_id = find_team_id_by_key(team_key)

        badge = {
          'swimmer_key' => swimmer_key,
          'team_key' => team_key,
          'season_id' => @season.id,
          'swimmer_id' => swimmer_id,
          'team_id' => team_id,
          'category_type_id' => nil,
          'category_type_code' => nil,
          'number' => '?',
          'badge_id' => nil
        }

        # Reuse category from swimmer entry if already computed (Phase 3 swimmers now carry this)
        # Fallback to computing if not available
        if year_of_birth.present? && gender_code.present? && meeting_date.present? && @categories_cache
          category_type_id, category_type_code = Import::CategoryComputer.compute_category(
            year_of_birth: year_of_birth,
            gender_code: gender_code,
            meeting_date: meeting_date,
            season: @season,
            categories_cache: @categories_cache
          )
          badge['category_type_id'] = category_type_id
          badge['category_type_code'] = category_type_code
        end

        # Try to match existing badge if we have all required keys
        # Guard clause: skip matching if any key is missing
        return badge unless swimmer_id && team_id && @season.id

        existing_badge = season_badges_by_swimmer_team[[swimmer_id, team_id]]

        if existing_badge
          badge['badge_id'] = existing_badge.id
          badge['category_type_id'] ||= existing_badge.category_type_id
          badge['category_type_code'] ||= existing_badge.category_type&.code
          badge['number'] = existing_badge.number.presence || badge['number']
          @logger&.info("[SwimmerSolver] Matched existing Badge ID=#{existing_badge.id} for '#{swimmer_key}' + '#{team_key}'")
        else
          @logger&.debug("[SwimmerSolver] No existing badge found for '#{swimmer_key}' + '#{team_key}' (will create new)")
        end

        badge
      rescue StandardError => e
        @logger&.error("[SwimmerSolver] Error matching badge for '#{swimmer_key}': #{e.message}")
        badge # Return badge without ID on error
      end

      # Find swimmer_id by swimmer_key from current swimmers being built
      # Note: This looks at swimmers array being built in this phase, not from saved phase3 file
      # Keys now have format: |LAST|FIRST|YOB or GENDER|LAST|FIRST|YOB
      def find_swimmer_id_by_key(swimmer_key)
        return nil if swimmer_key.blank?

        return @built_swimmer_id_by_key[swimmer_key] if @built_swimmer_id_by_key&.key?(swimmer_key)

        team_key = normalize_swimmer_key_for_lookup(swimmer_key, include_team: true)
        return @built_swimmer_id_by_key[team_key] if team_key.present? && @built_swimmer_id_by_key&.key?(team_key)

        partial_key = normalize_swimmer_key_for_lookup(swimmer_key)
        return nil if partial_key.blank?

        @built_swimmer_id_by_key&.[](partial_key)
      end

      # Rebuild a swimmer key to include the gender prefix.
      # Input key formats: |LAST|FIRST|YOB or |LAST|FIRST|YOB|TEAM or LAST|FIRST|YOB
      # Output: G|LAST|FIRST|YOB or G|LAST|FIRST|YOB|TEAM
      def rebuild_key_with_gender(key, gender_code)
        return key if key.blank? || gender_code.blank?

        parts = key.to_s.split('|')
        return key if parts.size < 3

        offset = swimmer_key_offset(parts)
        return key if parts.size < (offset + 3)

        last = parts[offset]
        first = parts[offset + 1]
        yob = parts[offset + 2]
        team = parts[(offset + 3)..]&.join('|')

        new_key = "#{gender_code}|#{last}|#{first}|#{yob}"
        team.present? ? "#{new_key}|#{team}" : new_key
      end

      def register_built_swimmer_entry(swimmer_entry)
        return unless swimmer_entry.is_a?(Hash)

        swimmer_key = swimmer_entry['key']
        swimmer_id = swimmer_entry['swimmer_id']
        return if swimmer_key.blank?

        @built_swimmer_id_by_key ||= {}
        @built_swimmer_id_by_key[swimmer_key] = swimmer_id if swimmer_id.to_i.positive?

        partial_key = normalize_swimmer_key_for_lookup(swimmer_key)
        @built_swimmer_id_by_key[partial_key] = swimmer_id if partial_key.present? && swimmer_id.to_i.positive?
        team_key = normalize_swimmer_key_for_lookup(swimmer_key, include_team: true)
        @built_swimmer_id_by_key[team_key] = swimmer_id if team_key.present? && swimmer_id.to_i.positive?
      end

      def normalize_swimmer_key_for_lookup(swimmer_key, include_team: false)
        return nil if swimmer_key.blank?

        parts = swimmer_key.to_s.split('|')
        return nil if parts.size < 3

        offset = swimmer_key_offset(parts)
        last_name = parts[offset]
        first_name = parts[offset + 1]
        year_of_birth = parts[offset + 2]
        team_name = parts[(offset + 3)..]&.join('|')
        return nil if last_name.blank? || first_name.blank?

        key = "|#{last_name}|#{first_name}|#{year_of_birth}"
        include_team && team_name.present? ? "#{key}|#{team_name}" : key
      end

      # Determine the offset into split key parts based on the first element:
      # - Single-char gender code (M/F) → offset 1
      # - Empty string (partial key starting with '|') → offset 1
      # - Otherwise (no prefix) → offset 0
      def swimmer_key_offset(parts)
        first = parts[0].to_s
        return 1 if first.match?(/\A[MF]\z/i)
        return 1 if first.blank?

        0
      end

      # Find team_id by team_key from phase2 data (indexed once per build)
      def find_team_id_by_key(team_key)
        phase2_team_id_by_key[team_key]
      end

      def phase2_team_id_by_key
        @phase2_team_id_by_key ||= if @phase2_data
                                     Array(@phase2_data.dig('data', 'teams')).each_with_object({}) do |t, index|
                                       index[t['key']] ||= t['team_id']
                                     end
                                   else
                                     {}
                                   end
      end

      # Badges of the current season indexed by [swimmer_id, team_id].
      # Loaded once per build instead of a find_by per badge entry; the pair is
      # unique per season (duplicate commits would fail the unique constraint).
      def season_badges_by_swimmer_team
        @season_badges_by_swimmer_team ||= GogglesDb::Badge
                                           .where(season_id: @season.id)
                                           .includes(:category_type)
                                           .each_with_object({}) do |badge, index|
                                             index[[badge.swimmer_id, badge.team_id]] ||= badge
                                           end
      end

      # Teammate badge set memoized per team (current + previous season).
      def teammate_badges_for(team_id)
        (@teammate_badges ||= {})[team_id.to_i] ||= GogglesDb::Badge
                                                    .where(team_id: team_id.to_i, season_id: recent_season_ids(limit: 2))
                                                    .includes(:swimmer)
                                                    .to_a
      end

      # Tiny immutable lookup tables, loaded once per build.
      def gender_types_by_id
        @gender_types_by_id ||= GogglesDb::GenderType.all.index_by(&:id)
      end

      def gender_type_by_code(code)
        @gender_type_by_code ||= {}
        key = code.to_s
        return @gender_type_by_code[key] if @gender_type_by_code.key?(key)

        @gender_type_by_code[key] = GogglesDb::GenderType.find_by(code: code)
      end

      def gender_type_code_of(swimmer)
        gender_types_by_id[swimmer.gender_type_id]&.code
      end

      # Build a reverse lookup: team_id => { key, match_percentage } from Phase 2 data.
      # Used to cross-reference badge teams with Phase 2 matched teams.
      def phase2_team_lookup_by_id
        @phase2_team_lookup_by_id ||= if @phase2_data
                                        teams = Array(@phase2_data.dig('data', 'teams'))
                                        teams.each_with_object({}) do |t, hash|
                                          tid = t['team_id'].to_i
                                          next unless tid.positive?

                                          hash[tid] = {
                                            'key' => t['key'],
                                            'match_percentage' => t['match_percentage'] || 0.0
                                          }
                                        end
                                      else
                                        {}
                                      end
      end

      # Add a badge, replacing any existing partial-key badge for the same swimmer+team+season.
      # This ensures that when a full-key badge (F|LAST|FIRST|YOB) is added, any existing partial-key
      # badge (|LAST|FIRST|YOB) for the same swimmer is removed to prevent duplicate commits.
      # Keeps O(1) bookkeeping per badge instead of scanning the array per add.
      def add_or_replace_badge(new_badge)
        new_key = new_badge['swimmer_key']
        new_parts = new_key.to_s.split('|')

        # Extract normalized identity (last|first|yob without gender) + team + season
        new_offset = swimmer_key_offset(new_parts)
        new_last = new_parts[new_offset]&.upcase
        new_first = new_parts[new_offset + 1]&.upcase
        new_yob = new_parts[new_offset + 2]
        new_team = new_badge['team_key']
        new_season = new_badge['season_id']
        identity = [new_last, new_first, new_yob, new_team, new_season]
        exact_key = [new_key, new_team, new_season]

        # Check if this is a full-key badge (has gender prefix)
        has_gender_prefix = new_key.to_s.match?(/^[MF]\|/)

        if has_gender_prefix
          # Remove any existing partial-key badge for the same swimmer+team+season
          @partial_badge_keys.delete(identity)&.each do |key|
            @badges_by_exact_key.delete(key)
          end
        end

        # Add the new badge (unless exact duplicate already exists)
        return if @badges_by_exact_key.key?(exact_key)

        @badges_by_exact_key[exact_key] = new_badge
        @partial_badge_keys[identity] << exact_key unless has_gender_prefix
      end

      # Deduplicate badges by normalized swimmer identity (last_name+first_name+yob) + team_key + season
      # When both partial-key (|LAST|FIRST|YOB) and full-key (F|LAST|FIRST|YOB) badges exist,
      # keep only the most complete one (with gender prefix and category data)
      def deduplicate_badges(badges)
        # Group by normalized identity: extract last|first|yob from swimmer_key
        grouped = badges.group_by do |badge|
          key = badge['swimmer_key']
          parts = key.to_s.split('|')
          # Handle both formats: GENDER|LAST|FIRST|YOB or |LAST|FIRST|YOB or LAST|FIRST|YOB
          offset = swimmer_key_offset(parts)
          last = parts[offset]
          first = parts[offset + 1]
          yob = parts[offset + 2]
          # Create normalized identity key (case-insensitive)
          "#{last&.upcase}|#{first&.upcase}|#{yob}|#{badge['team_key']}|#{badge['season_id']}"
        end

        # For each group, select the best badge (prefer full key with gender and category)
        grouped.values.map do |group|
          if group.size == 1
            group.first
          else
            # Sort to prefer: 1) has category_type_id, 2) has gender prefix in key, 3) has swimmer_id
            group.max_by do |b|
              score = 0
              score += 4 if b['swimmer_id'].present? # If the swimmer is already in the DB, we can derive the rest
              score += 2 if b['category_type_id'].present?
              score += 1 if b['swimmer_key'].to_s.match?(/^[MF]\|/) # Full keys happen often for new swimmers with all data
              score
            end
          end
        end
      end

      # Progress updates through the injected sink (see Import::Progress; Null by default)
      def broadcast_progress(message, current, total)
        @progress.call(message, current, total)
      end
    end
  end
end
