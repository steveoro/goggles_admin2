# frozen_string_literal: true

module DataFix
  # SwimmersController: Phase 3 (swimmers) review, edit and merge actions.
  class SwimmersController < BaseController
    def review_swimmers
      source_path = @source_path
      # Built when missing, when the 'swimmers' list is missing (older generator or corrupted file) or on rescan:
      # DataFix::Pipeline#build_needed?
      phase_path = pipeline.phase_path(3)
      return unless ensure_phase_file!(phase: 3, review_path: method(:review_swimmers_path))

      season = pipeline.season
      categories_cache = pipeline.categories_cache
      refresh_matches_if_db_changed!(3)
      @retry_needed = pipeline.settle!(3)
      pfm = PhaseFileManager.new(phase_path)
      @phase3_meta = pfm.meta
      @phase3_data = pfm.data
      base_dir = File.dirname(source_path)

      # Meeting date for category computation (phase 1 header_date, else the source date)
      meeting_date = pipeline.meeting_date

      detector = Phase3::RelayEnrichmentDetector.new(
        source_path: source_path,
        phase3_swimmers: @phase3_data.fetch('swimmers', []),
        season: season,
        meeting_date: meeting_date,
        categories_cache:
      )
      @show_new_relay_swimmers = params[:show_new_relay_swimmers].present?
      detected = detector.detect
      @relay_enrichment_summary = DataFix::RelayEnrichmentFilter.filter_relay_enrichment_summary(detected, @show_new_relay_swimmers, @phase3_data)
      # (same count as the Phase 3 verdict: new-only legs hidden; reused by the stepper)
      verdict_summary = @relay_enrichment_summary
      verdict_summary = DataFix::RelayEnrichmentFilter.filter_relay_enrichment_summary(detected, false, @phase3_data) if @show_new_relay_swimmers
      pipeline.relay_enrichment_count = verdict_summary.size
      @auxiliary_phase3_files = Dir.glob(File.join(base_dir, '*-phase3*.json'))
                                   .reject { |path| path == phase_path || path.match?(/\.orig(-\d+)?\.json\z/) }
                                   .sort
      stored_auxiliary = Array(@phase3_meta['auxiliary_phase3_paths']).filter_map do |stored_path|
        next if stored_path.blank?

        begin
          Pathname.new(File.expand_path(stored_path, base_dir)).to_s
        rescue StandardError
          nil
        end
      end
      @selected_auxiliary_phase3_files = stored_auxiliary & @auxiliary_phase3_files

      swimmers_state_cookie_scope = data_fix_review_cookie_scope(prefix: 'swimmers', file_path: @file_path)

      # Idempotent: writes phase 2 (re-stamped) only when a new conflict hint appears (normally done at build time)
      consistency_stats = pipeline.harmonize!
      if consistency_stats.values.sum.positive?
        summary = {
          'data_fix.flash.conflicts_detected' => consistency_stats[:phase2_conflicts_detected],
          'data_fix.flash.missing_links_detected' => consistency_stats[:phase2_missing_links_detected],
          'data_fix.flash.hints_added' => consistency_stats[:phase2_conflict_hints_added]
        }.select { |_key, count| count.positive? }.map { |key, count| I18n.t(key, count:) }
        flash.now[:notice] = { body: I18n.t('data_fix.flash.cross_phase_review', summary: summary.join(', ')), sticky: true }
      end

      swimmers = Array(@phase3_data['swimmers'])
      sticky_warnings = []
      duplicate_summary = DataFix::Phase3Harmonizer.annotate_swimmer_badge_duplicates!(swimmers)
      # (one swimmer under two keys, e.g. a team name cut at two widths: 'Same swimmer as' on the new ones)
      DataFix::SharedSwimmerIds.annotate_same_swimmers!(swimmers, team_ids: phase2_team_ids)
      # (0.20.35: two new swimmers that may be one, a duplicate or a refused commit: red, sticky)
      twin_pairs = DataFix::SharedSwimmerIds.annotate_twins!(swimmers, team_ids: phase2_team_ids)
      flash.now[:alert] = { body: I18n.t('data_fix.flash.new_swimmer_twins', count: twin_pairs), sticky: true } if twin_pairs.positive?
      if duplicate_summary[:swimmers_with_duplicates].positive?
        sticky_warnings << I18n.t('data_fix.flash.duplicate_badges', count: duplicate_summary[:swimmers_with_duplicates],
                                                                     seasons: duplicate_summary[:duplicate_seasons].join(', '))
      end
      # (DataFix::BadgeTeamChange: a pending change keeps the swimmer in review even when confirmed)
      team_changes = DataFix::Phase3Harmonizer.annotate_badge_team_changes!(swimmers, badge_team_change_detections(@phase3_data))
      changes_count = team_changes[:moves] + team_changes[:creates]
      if changes_count.positive?
        sticky_warnings << I18n.t('data_fix.flash.badge_team_changes', count: changes_count, **team_changes.slice(:pending, :moves, :creates))
      end
      flash.now[:warning] = { body: sticky_warnings.join(' '), sticky: true } if sticky_warnings.any?
      # (swimmer_key => team_key of its badge, shown on the cards)
      @team_key_by_swimmer_key = team_keys_by_swimmer_key(@phase3_data)

      apply_review_filters(
        collection: swimmers,
        prefix: 'swimmers',
        cookie_scope: swimmers_state_cookie_scope,
        default_per_page: 100,
        text_fields: %w[last_name first_name complete_name key],
        default_filter_state: 'review'
      ) do |list, state|
        case state
        # Filter swimmers needing review (DataFix::ReviewRules): unconfirmed matches under the 89% bar, gender-guessed,
        # auto-assigned from a secondary match or with duplicate badges, plus the unconfirmed new swimmers.
        # A saved (confirmed) swimmer leaves it.
        when 'review'
          list.select { |s| DataFix::ReviewRules.swimmer_in_review_filter?(s) }
        # Filter swimmers where the current name differs from the original import key
        when 'diff_key'
          list.reject do |s|
            complete_name = s['complete_name'].to_s.strip.downcase
            # Extract LAST|FIRST from key by stripping gender prefix, YOB, and team token
            key_name = s['key'].to_s.sub(/^[MF]\|/i, '').split('|').first(2).join(' ').strip.downcase
            complete_name == key_name
          end
        else
          list
        end
      end

      # (phase 12) next/previous issue across the pages of the filtered list
      @issue_nav = DataFix::IssueNav.for_list(@filtered_collection.map { |swimmer| DataFix::IssueMarkers.swimmer(swimmer).present? },
                                              page: @page, per_page: @per_page) do |page, position|
        review_swimmers_path(file_path: @file_path, phase3_v2: 1, filter_state: @filter_state, q: @q.presence,
                             swimmers_per_page: @per_page, swimmers_page: page, anchor: "swimmer-card-#{position}")
      end
    end

    # Update a single Phase 3 swimmer entry by key
    def update_phase3_swimmer
      file_path = @file_path
      source_path = @source_path
      swimmer_key = params[:swimmer_key]

      if swimmer_key.blank?
        flash[:warning] = I18n.t('data_import.errors.invalid_request')
        redirect_to(sources_results_path) && return
      end

      phase_path = source_resolver.default_phase_path_for(source_path, 3)
      pfm = PhaseFileManager.new(phase_path)
      data = pfm.data || {}
      swimmers = Array(data['swimmers'])

      # Find swimmer by key (not index, since filtering changes indices)
      swimmer_index = swimmers.find_index { |s| s['key'] == swimmer_key }
      if swimmer_index.nil?
        flash[:warning] = I18n.t('data_import.data_fix.swimmer_not_found', key: swimmer_key)
        redirect_to(review_swimmers_path(file_path:, phase3_v2: 1)) && return
      end

      # Get swimmer params - handle nested params from AutoComplete
      swimmer_params = params[:swimmer] || {}

      # Update the swimmer at the found index
      swimmer = swimmers[swimmer_index]
      old_swimmer_id = swimmer['swimmer_id']
      # Saving the card confirms the row: it leaves the review filter (DataFix::ReviewRules); the operator decided
      # about an id the solver released ('shared_id_released', Import::Solvers::SwimmerSolver)
      swimmer['confirmed'] = true
      swimmer.delete('shared_id_released')
      swimmer['complete_name'] = swimmer_params[:complete_name]&.strip if swimmer_params.key?(:complete_name)
      swimmer['first_name'] = swimmer_params[:first_name]&.strip if swimmer_params.key?(:first_name)
      swimmer['last_name'] = swimmer_params[:last_name]&.strip if swimmer_params.key?(:last_name)
      old_year_of_birth = swimmer['year_of_birth'].to_i
      swimmer['year_of_birth'] = swimmer_params[:year_of_birth].to_i if swimmer_params.key?(:year_of_birth)
      swimmer['gender_type_code'] = swimmer_params[:gender_type_code]&.strip if swimmer_params.key?(:gender_type_code)
      if swimmer_params.key?(:id)
        swimmer_id_num = swimmer_params[:id].to_i
        swimmer['swimmer_id'] = swimmer_id_num.positive? ? swimmer_id_num : nil
      end
      category_refreshed = refresh_swimmer_category!(swimmer, year_changed: swimmer['year_of_birth'].to_i != old_year_of_birth)
      store_twin_answer!(swimmer, swimmers, swimmer_params[:twin_answer].to_s) if swimmer_params.key?(:twin_answer)

      data['swimmers'] = swimmers

      # Keep badges in sync with swimmer edits (ID and existing badge lookup)
      badges = Array(data['badges'])
      season_id = data['season_id'] || params[:season_id]
      canonical_swimmer_key = swimmer['key']
      badges.each do |badge|
        bkey = badge['swimmer_key']
        next unless DataFix::SwimmerKey.swimmer_key_match?(bkey, swimmer_key, canonical_swimmer_key)

        badge['swimmer_id'] = swimmer['swimmer_id']
        badge['swimmer_key'] = canonical_swimmer_key if canonical_swimmer_key.present?
        badge.merge!(swimmer.slice('category_type_id', 'category_type_code')) if category_refreshed
        resolved_badge_id = nil
        if swimmer['swimmer_id'].to_i.positive? && badge['team_id'].to_i.positive? && season_id.to_i.positive?
          resolved_badge_id = GogglesDb::Badge.find_by(
            season_id: season_id,
            swimmer_id: swimmer['swimmer_id'],
            team_id: badge['team_id']
          )&.id
        end

        # Always overwrite with deterministic resolution (or nil) to avoid stale bindings.
        # (keys assigned in place: the operator's 'team_change_choice' survives, see DataFix::BadgeTeamChange)
        badge['badge_id'] = resolved_badge_id
      end
      data['badges'] = badges

      # The badge team change choice of the card's panel (same checks as #update_badge_team_change; a refusal
      # leaves the choice as it was and warns, the swimmer is saved anyway)
      team_change_warning = nil
      if params[:badge_team_change_action].present?
        team_change_warning = store_badge_team_change_choice!(data, swimmer, action: params[:badge_team_change_action],
                                                                             from_badge_id: params[:badge_team_change_from_badge_id],
                                                                             team_key: params[:badge_team_change_team_key])
      end

      meta = pfm.meta || {}
      pfm.write!(data: data, meta: meta)

      cascade_count = DataFix::SwimmerCascade.cascade_swimmer_to_data_import_rows(
        source_path: source_path,
        old_swimmer_key: swimmer_key,
        canonical_swimmer_key: canonical_swimmer_key,
        old_swimmer_id: old_swimmer_id,
        new_swimmer_id: swimmer['swimmer_id'],
        season_id: season_id,
        phase3_badges: badges,
        other_swimmer_keys: swimmers.each_with_index.filter_map { |other, index| other['key'] unless index == swimmer_index }
      )
      cascade_info = I18n.t('data_fix.flash.swimmer_cascaded', count: cascade_count) if cascade_count.positive?
      restamp_after_cascade!(phases: [5], keys: ['p3'])

      respond_to do |format|
        # (phase 12) saved in place: the card, the stepper and the toasts are replaced
        format.turbo_stream do
          render_swimmer_saved(swimmer_key: canonical_swimmer_key.presence || swimmer_key, cascade_info:, warning: team_change_warning)
        end
        format.html do
          flash[:info] = cascade_info if cascade_info
          if team_change_warning
            # (the phase was written: marked now, since a warning flash makes the after_action skip the marker)
            mark_phase_edited_now!
            flash[:warning] = team_change_warning
          end
          # Preserve pagination and filter params
          redirect_params = review_redirect_params(v2_flag: :phase3_v2, keep: %i[swimmers_page swimmers_per_page q filter_state])
          redirect_to review_swimmers_path(redirect_params), notice: I18n.t('data_import.messages.updated')
        end
      end
    end

    # Stores the operator's choice for the badge team change of a swimmer (DataFix::BadgeTeamChange): 'move' the old
    # season badge to the new team, or 'create' a new badge. Params: swimmer_key, team_key (of its badge), card_index,
    # team_change_action, from_badge_id (the old badge shown to the operator). The detection is recomputed first:
    # when it is gone or names another old badge, or when a move is no longer possible, nothing is written (warning).
    # The choice does not set 'confirmed'.
    def update_badge_team_change
      swimmer_key = params[:swimmer_key]
      phase_path = source_resolver.default_phase_path_for(@source_path, 3)
      pfm = PhaseFileManager.new(phase_path)
      data = pfm.data || {}
      swimmer = swimmer_key.present? ? Array(data['swimmers']).find { |row| row['key'] == swimmer_key } : nil
      return badge_team_change_refused(I18n.t('data_import.data_fix.swimmer_not_found', key: swimmer_key)) unless swimmer

      warning = store_badge_team_change_choice!(data, swimmer, action: params[:team_change_action].presence || params[:badge_team_change_action],
                                                               from_badge_id: params[:from_badge_id] || params[:badge_team_change_from_badge_id],
                                                               team_key: params[:team_key].presence || params[:badge_team_change_team_key])
      return badge_team_change_refused(warning) if warning

      pfm.write!(data:, meta: pfm.meta || {})
      notice = I18n.t('data_fix.flash.badge_team_change_saved')
      respond_to do |format|
        format.turbo_stream { render_swimmer_saved(swimmer_key:, cascade_info: nil, notice:) }
        format.html do
          redirect_to(review_swimmers_path(review_redirect_params(v2_flag: :phase3_v2, keep: %i[swimmers_page swimmers_per_page q filter_state])),
                      notice:)
        end
      end
    end

    # Add a new blank swimmer to Phase 3
    def add_swimmer
      source_path = @source_path
      phase_path = source_resolver.default_phase_path_for(source_path, 3)
      pfm = PhaseFileManager.new(phase_path)
      data = pfm.data || {}
      swimmers = Array(data['swimmers'])

      # Create a new blank swimmer entry
      new_index = swimmers.size + 1
      new_swimmer = {
        'key' => "NEW|SWIMMER|#{new_index}",
        'last_name' => 'NEW',
        'first_name' => 'SWIMMER',
        'year_of_birth' => Time.zone.now.year - 30,
        'gender_type_code' => 'M',
        'complete_name' => "NEW SWIMMER #{new_index}",
        'swimmer_id' => nil,
        'fuzzy_matches' => []
      }

      swimmers << new_swimmer
      data['swimmers'] = swimmers

      meta = pfm.meta || {}
      pfm.write!(data: data, meta: meta)

      redirect_params = review_redirect_params(v2_flag: :phase3_v2,
                                               keep: %i[swimmers_page swimmers_per_page q filter_state])

      redirect_to review_swimmers_path(redirect_params), notice: I18n.t('data_fix.flash.swimmer_added')
    end

    # Merge auxiliary Phase 3 files to enrich relay swimmers
    def merge_phase3_swimmers
      file_path = @file_path
      source_path = @source_path
      selected_paths = Array(params[:auxiliary_paths]).compact_blank
      base_dir = File.dirname(source_path)
      phase_path = source_resolver.default_phase_path_for(source_path, 3)

      unless File.exist?(phase_path)
        flash[:warning] = I18n.t('data_import.relay_enrichment.errors.missing_phase_file')
        redirect_to(review_swimmers_path(file_path:, phase3_v2: 1)) && return
      end

      if selected_paths.empty?
        flash[:warning] = I18n.t('data_import.relay_enrichment.errors.no_selection')
        redirect_to(review_swimmers_path(file_path:, phase3_v2: 1)) && return
      end

      pfm = PhaseFileManager.new(phase_path)
      data = pfm.data || {}
      meta = pfm.meta || {}

      warnings = []
      resolved_aux_paths = selected_paths.filter_map do |raw|
        abs_path = Pathname.new(File.expand_path(raw, base_dir)).to_s
        if File.exist?(abs_path)
          abs_path
        else
          warnings << I18n.t('data_import.relay_enrichment.errors.missing_file', file: File.basename(raw))
          nil
        end
      rescue StandardError
        warnings << I18n.t('data_import.relay_enrichment.errors.invalid_path', path: raw)
        nil
      end

      if resolved_aux_paths.empty?
        flash[:warning] = warnings.presence || I18n.t('data_import.relay_enrichment.errors.no_valid_files')
        redirect_to(review_swimmers_path(file_path:, phase3_v2: 1)) && return
      end

      merger = Phase3::RelayMergeService.new(data.deep_dup)

      # First, enrich from own badges (same file) - badges often have gender from individual results
      merger.self_enrich!

      resolved_aux_paths.each do |aux_path|
        payload = JSON.parse(File.read(aux_path))
        aux_data = payload.is_a?(Hash) ? payload['data'] || payload : {}
        merger.merge_from(aux_data)
      rescue JSON::ParserError
        warnings << I18n.t('data_import.relay_enrichment.errors.unreadable_file', file: File.basename(aux_path))
      end

      merged_data = merger.result
      %w[meeting_event meeting_program meeting_individual_result meeting_relay_result].each do |key|
        merged_data[key] = [] if merged_data.key?(key)
      end

      relative_aux_paths = resolved_aux_paths.map do |abs|
        Pathname.new(abs).relative_path_from(Pathname.new(base_dir)).to_s
      rescue StandardError
        abs
      end

      meta['auxiliary_phase3_paths'] = relative_aux_paths

      pfm.write!(data: merged_data, meta: meta)

      stats = merger.stats
      flash[:notice] = I18n.t('data_import.relay_enrichment.merge_success',
                              swimmers_updated: stats[:swimmers_updated],
                              badges_added: stats[:badges_added])

      # Add warning for ambiguous partial matches
      ambiguous = stats[:partial_matches_ambiguous] || []
      if ambiguous.any?
        ambiguous_names = ambiguous.map { |a| "#{a[:name]} (#{a[:issue]})" }.join(', ')
        warnings << I18n.t('data_import.relay_enrichment.ambiguous_matches', names: ambiguous_names)
      end

      flash[:warning] = warnings.join(' ') if warnings.present?

      redirect_to review_swimmers_path(file_path:, phase3_v2: 1)
    end

    # Delete a swimmer entry from Phase 3 and clear downstream phase data
    def delete_swimmer
      file_path = @file_path
      source_path = @source_path
      swimmer_key = params[:swimmer_key]

      if swimmer_key.blank?
        flash[:warning] = I18n.t('data_import.errors.invalid_request')
        redirect_to(sources_results_path) && return
      end

      phase_path = source_resolver.default_phase_path_for(source_path, 3)
      pfm = PhaseFileManager.new(phase_path)
      data = pfm.data || {}
      swimmers = Array(data['swimmers'])

      # Find and remove swimmer by key (not index, since filtering changes indices)
      swimmer_index = swimmers.find_index { |s| s['key'] == swimmer_key }
      if swimmer_index.nil?
        flash[:warning] = I18n.t('data_import.data_fix.swimmer_not_found', key: swimmer_key)
        redirect_to(review_swimmers_path(file_path:, phase3_v2: 1)) && return
      end

      # Remove the swimmer at the found index
      swimmers.delete_at(swimmer_index)
      data['swimmers'] = swimmers

      meta = pfm.meta || {}
      pfm.write!(data: data, meta: meta)

      # Preserve pagination and filter params
      redirect_params = review_redirect_params(v2_flag: :phase3_v2,
                                               keep: %i[swimmers_page swimmers_per_page q filter_state])

      redirect_to review_swimmers_path(redirect_params), notice: I18n.t('data_import.messages.updated')
    end

    private

    # Phase 2 team key => bound team id (DataFix::SharedSwimmerIds.team_ids_for).
    def phase2_team_ids
      DataFix::SharedSwimmerIds.team_ids_for(pipeline.phase_data(2)['teams'])
    end

    # swimmer_key => team_key of its Phase 3 badge.
    def team_keys_by_swimmer_key(phase3_data)
      Array(phase3_data['badges']).each_with_object({}) { |badge, memo| memo[badge['swimmer_key']] = badge['team_key'] if badge['swimmer_key'] }
    end

    # Turbo-stream answer of a swimmer saved in place (update_phase3_swimmer.turbo_stream.haml): the phase file is the
    # one the HTML path writes; the edit marker is written first, so that the replaced stepper shows it.
    def render_swimmer_saved(swimmer_key:, cascade_info:, notice: nil, warning: nil)
      mark_phase_edited_now!
      set_api_url
      phase3_data = PhaseFileManager.new(pipeline.phase_path(3)).data || {}
      swimmers = Array(phase3_data['swimmers'])
      DataFix::Phase3Harmonizer.annotate_swimmer_badge_duplicates!(swimmers)
      DataFix::SharedSwimmerIds.annotate_same_swimmers!(swimmers, team_ids: phase2_team_ids)
      DataFix::SharedSwimmerIds.annotate_twins!(swimmers, team_ids: phase2_team_ids)
      @swimmer_key = swimmer_key
      @swimmer_hash = swimmers.find { |swimmer| swimmer['key'] == swimmer_key } || {}
      own_keys = swimmer_badges(phase3_data, @swimmer_hash).map { |badge| DataFix::BadgeTeamChange.key_for(badge) }
      DataFix::Phase3Harmonizer.annotate_badge_team_changes!([@swimmer_hash], badge_team_change_detections(phase3_data, only_keys: own_keys)) if own_keys.any?
      @swimmer_team_key = team_keys_by_swimmer_key(phase3_data)[swimmer_key]
      @card_index = params[:card_index].presence&.to_i || swimmers.index(@swimmer_hash).to_i
      flash.now[:notice] = notice || I18n.t('data_import.messages.updated')
      flash.now[:info] = cascade_info if cascade_info
      flash.now[:warning] = warning if warning
      render 'data_fix/update_phase3_swimmer'
    end

    # The DataFix::BadgeTeamChange detections of +phase3_data+ (in memory: possibly not written yet) for the current
    # source: Phase 2, season, Phase 1 meeting and source path read through the pipeline.
    def badge_team_change_detections(phase3_data, only_keys: nil)
      DataFix::BadgeTeamChange.from_phase_data(phase3_data:, only_keys:, **DataFix::BadgeTeamChange.context_for(pipeline, phase3_data:))
    end

    # The phase3 badge entries of +swimmer+ (by swimmer key, exact or partial).
    def swimmer_badges(phase3_data, swimmer)
      return [] if swimmer.blank? || swimmer['key'].blank?

      Array(phase3_data['badges']).select { |badge| DataFix::SwimmerKey.swimmer_key_match?(badge['swimmer_key'], swimmer['key'], swimmer['key']) }
    end

    # Sets the category of +swimmer+ from its year of birth when it has none (a new swimmer printed without a gender
    # gets no category from the solver, and stays "incomplete" until it has one) or when the year was just edited.
    # Returns the category code written, nil when nothing changed (also when it can't be computed).
    def refresh_swimmer_category!(swimmer, year_changed:)
      return unless swimmer['category_type_id'].blank? || year_changed
      return if swimmer['gender_type_code'].blank? || swimmer['year_of_birth'].to_i <= 0

      meeting_date = pipeline.meeting_date
      return if meeting_date.blank? || pipeline.season.nil?

      category_type_id, category_type_code = Import::CategoryComputer.compute_category(
        year_of_birth: swimmer['year_of_birth'].to_i, gender_code: swimmer['gender_type_code'],
        meeting_date:, season: pipeline.season, categories_cache: pipeline.categories_cache
      )
      return if category_type_id.blank?

      swimmer['category_type_id'] = category_type_id
      swimmer['category_type_code'] = category_type_code
    end

    # Recomputes the badge team change of +swimmer+'s badge entry (the one of +team_key+; the first one without a
    # team key) in +phase3_data+ and stores the operator's +action+ on it (DataFix::BadgeTeamChange.store_choice!),
    # unless the entry or the detection is gone, or the detection names another old badge than +from_badge_id+
    # (stale), or the move is no longer possible. Returns nil once stored, else the warning (nothing changed).
    def store_badge_team_change_choice!(phase3_data, swimmer, action:, from_badge_id:, team_key:)
      action = action.to_s
      return I18n.t('data_import.errors.invalid_request') unless DataFix::BadgeTeamChange::ACTIONS.include?(action)

      badges = swimmer_badges(phase3_data, swimmer)
      badge = team_key.present? ? badges.find { |row| row['team_key'] == team_key } : badges.first
      key = badge && DataFix::BadgeTeamChange.key_for(badge)
      detection = key && badge_team_change_detections(phase3_data, only_keys: [key])[key]
      return I18n.t('data_fix.flash.badge_team_change_stale') if detection.nil? || detection['from_badge_id'].to_i != from_badge_id.to_i
      return I18n.t('data_fix.flash.badge_team_change_not_movable') if action == 'move' && detection['movable'] != true

      DataFix::BadgeTeamChange.store_choice!(badge, detection:, action:, user_id: current_user&.id)
      nil
    end

    # A refused badge team change choice: nothing written (no edit marker), a warning toast (Turbo, 409) or a
    # redirect back to Step 3 with the warning.
    def badge_team_change_refused(message)
      respond_to do |format|
        format.turbo_stream { render_flash_stream(warning: message, status: :conflict) }
        format.html do
          redirect_to(review_swimmers_path(review_redirect_params(v2_flag: :phase3_v2, keep: %i[swimmers_page swimmers_per_page q filter_state])),
                      flash: { warning: message })
        end
      end
    end

    # (0.20.35) Stores the operator's answer of a new swimmer's card about a twin card (+answer+: 'same:<key>',
    # 'apart:<key>' or 'clear:') so that the cards never disagree: 'alias_of' always names a card without one (the end
    # of the chain, never a loop), 'not_twin_of' goes on both new cards, and the latest answer about a pair replaces
    # the earlier one on either card. The other card may be bound to a DB swimmer.
    def store_twin_answer!(swimmer, swimmers, answer)
      return unless swimmer['swimmer_id'].to_i <= 0 && swimmer['key'].present?

      choice, key = answer.split(':', 2)
      return clear_twin_answer!(swimmer, swimmers) if choice == 'clear'

      other = swimmers.find { |entry| entry['key'].present? && entry['key'] == key && entry['key'] != swimmer['key'] }
      return unless other

      if choice == 'same' then store_same_answer!(swimmer, other, swimmers)
      elsif choice == 'apart' then store_apart_answer!(swimmer, other, swimmers)
      end
    end

    def store_same_answer!(swimmer, other, swimmers)
      drop_not_twin!(swimmer, other['key'])
      drop_not_twin!(other, swimmer['key'])
      target = twin_root(other, swimmers)
      # (+other+ already ends on this card: this card stays the one the others point at)
      return swimmer.delete('alias_of') if target.nil? || target.equal?(swimmer)

      swimmer['alias_of'] = target['key']
      swimmers.each { |entry| entry['alias_of'] = target['key'] if entry['alias_of'] == swimmer['key'] }
    end

    def store_apart_answer!(swimmer, other, swimmers)
      if twin_root(other, swimmers).equal?(swimmer)
        other.delete('alias_of')
      elsif twin_root(swimmer, swimmers).equal?(twin_root(other, swimmers))
        swimmer.delete('alias_of')
      end
      swimmer['not_twin_of'] = Array(swimmer['not_twin_of']) | [other['key']]
      other['not_twin_of'] = Array(other['not_twin_of']) | [swimmer['key']] if other['swimmer_id'].to_i <= 0
    end

    def clear_twin_answer!(swimmer, swimmers)
      swimmer.delete('alias_of')
      swimmer.delete('not_twin_of')
      swimmers.each { |entry| drop_not_twin!(entry, swimmer['key']) if Array(entry['not_twin_of']).include?(swimmer['key']) }
    end

    # The card at the end of the 'alias_of' chain of +entry+ (+entry+ itself without one; nil on a loop).
    def twin_root(entry, swimmers)
      seen = []
      current = entry
      while current['alias_of'].present?
        return nil if seen.include?(current['key'])

        seen << current['key']
        target = swimmers.find { |other| other['key'] == current['alias_of'] }
        return current unless target

        current = target
      end
      current
    end

    def drop_not_twin!(entry, key)
      apart = Array(entry['not_twin_of']) - [key]
      apart.empty? ? entry.delete('not_twin_of') : entry['not_twin_of'] = apart
    end
  end
end
