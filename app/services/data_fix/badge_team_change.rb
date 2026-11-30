# frozen_string_literal: true

module DataFix
  #
  # = DataFix::BadgeTeamChange
  #
  # The one rule for a swimmer whose Phase 3 badge targets a team while the swimmer already holds a badge of the
  # import season on ANOTHER team (e.g. meeting 20144: a first import fuzzy-matched a team key to the wrong team and
  # created season badges there; the authoritative re-import sets the key to a new team). Without it, Phase 6 would
  # create a second season badge next to the old one and nobody would be warned.
  #
  # Computed in memory against the live DB with batched queries (one badge query whatever the number of rows), by
  # Step 3 (page, card, endpoint), the Phase 3 verdict and the Phase 5/6 code: nothing it computes is written to the
  # phase file, except the operator's choice ('team_change_choice' of the phase3 badge entry, see #store_choice!).
  # A phase3 'badge_id' keeps meaning "exact (swimmer, team, season) match only": a move never travels through it.
  #
  # == Rule (per phase3 badge entry with a swimmer id)
  # 1. target team: the Phase 2 team_id of the entry's team key when Phase 2 lists the key (Phase 3 is not rebuilt
  #    after the Step 2 cascades: Phase 2 is the authority, as for the committer), else the entry's team_id;
  #    nil = a new team;
  # 2. only the swimmer's badges of the import season count (previous seasons are ignored on purpose);
  # 3. a badge on the target team: no change; no badge on another team: no change;
  # 4. one badge on another team is the old badge ('from_badge_id'); two or more: blocker 'ambiguous';
  # 5. blockers of the old badge:
  #    - 'used_elsewhere': Maintenance::BadgeReferences.outside_meeting (results of other meetings, relay swimmers,
  #      entries, reservations, payments, season scores, staging rows of other sources);
  #    - 'goggle_cup': a cup of the old team enlists the swimmer (Maintenance::BadgeReferences.cups_by_badge);
  #    - 'used_by_this_import': another phase3 badge entry uses the old badge (its badge_id, or the same swimmer
  #      targeting the old team), or a staging row of this source points to it for another swimmer key or team key
  #      (any staged relay swimmer counts: relays are not moved);
  # 6. 'movable' = no blocker; 'default_action' = 'move' when movable and results of this meeting use the old badge,
  #    else 'create' (an unused movable badge can still be moved by the operator's choice);
  # 7. the stored choice is valid only while its facts (CHOICE_FACTS) equal the detection and, for a move, the badge
  #    is still movable; a stale choice is ignored ('choice_stale') and the row returns to review;
  # 8. effective 'action' = the valid choice's action, else the default; 'resolved' = a valid choice exists.
  #
  # == Detection (String keys)
  # swimmer_key, team_key, swimmer_id, season_id, to_team_id (nil = new team), to_team_name, candidate_badge_ids
  # (sorted), candidates [{badge_id, team_id, team_name, category_code}], from_badge_id, from_team_id, from_team_name,
  # from_team_affiliation_id, from_category_type_id, from_category_code, meeting_results (results of this meeting
  # using the old badge), references ({table => count} outside this meeting/source), goggle_cups [{id, description}],
  # blockers, movable, default_action, choice, choice_stale, action, resolved.
  #
  # == Usage
  #   detections = DataFix::BadgeTeamChange.for_pipeline(pipeline)  # => { "swimmer_key|team_key" => detection }
  #   DataFix::BadgeTeamChange.store_choice!(badge, detection: detections[key], action: 'create', user_id: 1)
  #
  module BadgeTeamChange
    ACTIONS = %w[move create].freeze
    BLOCKERS = %w[ambiguous used_elsewhere goggle_cup used_by_this_import].freeze
    CHOICE_KEY = 'team_change_choice'
    # The facts a choice was made on: it applies only while they equal the current detection.
    CHOICE_FACTS = %w[from_badge_id from_team_id candidate_badge_ids to_team_key].freeze

    module_function

    # "swimmer_key|team_key" of a phase3 badge entry (or of a detection).
    def key_for(badge)
      "#{badge['swimmer_key']}|#{badge['team_key']}"
    end

    # { team_key => team_id or nil (new team) } of the Phase 2 teams (first entry per key).
    def team_id_by_key(phase2_data)
      phase2_teams(phase2_data).transform_values { |team| positive_id(team['team_id']) }
    end

    # { team_key => editable name } of the Phase 2 teams (names of the new teams).
    def team_name_by_key(phase2_data)
      phase2_teams(phase2_data).transform_values { |team| team['editable_name'].presence || team['name'].presence }.compact
    end

    # { "swimmer_key|team_key" => detection } for the badge entries (phase3 'badges') of +badges+; +only_keys+ limits
    # the detected entries (every entry still counts for 'used_by_this_import'). +team_name_by_key+: names of the
    # target teams (Phase 2), else the DB name or the team key.
    def detect_all(badges:, team_id_by_key:, season_id:, meeting_id:, source_path:, only_keys: nil, team_name_by_key: {})
      Detector.new(badges:, team_id_by_key:, season_id:, meeting_id:, source_path:, only_keys:, team_name_by_key:).call
    end

    def from_phase_data(phase2_data:, phase3_data:, season_id:, meeting_id:, source_path:, only_keys: nil)
      detect_all(badges: Array(phase3_data.to_h['badges']), team_id_by_key: team_id_by_key(phase2_data), season_id:, meeting_id:,
                 source_path:, only_keys:, team_name_by_key: team_name_by_key(phase2_data))
    end

    # The detections of a DataFix::Pipeline source ({} when phase 2 or 3 is missing or the season is unknown).
    def for_pipeline(pipeline, only_keys: nil)
      return {} unless pipeline.phase_exists?(2) && pipeline.phase_exists?(3)

      phase3_data = pipeline.phase_data(3)
      context = context_for(pipeline, phase3_data:)
      return {} unless context[:season_id]

      from_phase_data(phase3_data:, only_keys:, **context)
    end

    # The inputs of #from_phase_data but the phase3 data: Phase 2 data, season (phase 3, else phase 1, else the
    # source folder), Phase 1 meeting id (nil = new meeting) and source path (the staging rows' phase_file_path).
    def context_for(pipeline, phase3_data: nil)
      phase1_data = pipeline.phase_data(1)
      phase3_data ||= pipeline.phase_data(3)
      season_id = positive_id(phase3_data.to_h['season_id']) || positive_id(phase1_data['season_id']) || pipeline_season_id(pipeline)
      { phase2_data: pipeline.phase_data(2), season_id:, meeting_id: positive_id(phase1_data['id']), source_path: pipeline.source_path }
    end

    # Stores the operator's choice on the phase3 badge entry +badge+ (written by the caller with the phase file),
    # with the facts of +detection+ it was made on. Raises ArgumentError for an unknown action, a detection of
    # another entry, or a 'move' of a badge that can't move.
    def store_choice!(badge, detection:, action:, user_id: nil)
      action = action.to_s
      raise ArgumentError, "unknown badge team change action #{action.inspect}" unless ACTIONS.include?(action)
      raise ArgumentError, 'no badge team change detected' unless detection.is_a?(Hash)
      raise ArgumentError, "detection #{key_for(detection)} is not of badge #{key_for(badge)}" unless key_for(detection) == key_for(badge)
      if action == 'move' && detection['movable'] != true
        raise ArgumentError, "badge #{detection['from_badge_id'].inspect} can't be moved: #{Array(detection['blockers']).join(', ')}"
      end

      badge[CHOICE_KEY] = choice_facts(detection).merge(
        'action' => action, 'season_id' => detection['season_id'], 'chosen_at' => Time.current.utc.iso8601, 'user_id' => user_id
      )
    end

    # +detection+ completed with the stored +choice+: choice, choice_stale, action, resolved.
    def apply_choice(detection, choice)
      choice = nil unless choice.is_a?(Hash)
      valid = choice_valid?(choice, detection)
      detection.merge('choice' => choice, 'choice_stale' => !choice.nil? && !valid,
                      'action' => valid ? choice['action'] : detection['default_action'], 'resolved' => valid)
    end

    def choice_valid?(choice, detection)
      return false unless choice.is_a?(Hash) && ACTIONS.include?(choice['action'])
      return false if choice['action'] == 'move' && detection['movable'] != true

      choice_facts(choice) == choice_facts(detection.merge('to_team_key' => detection['team_key']))
    end

    # The CHOICE_FACTS of a choice or of a detection (normalized: ids, sorted id list, String key).
    def choice_facts(source)
      to_team_key = source.key?('to_team_key') ? source['to_team_key'] : source['team_key']
      { 'from_badge_id' => positive_id(source['from_badge_id']), 'from_team_id' => positive_id(source['from_team_id']),
        'candidate_badge_ids' => Array(source['candidate_badge_ids']).map(&:to_i).sort, 'to_team_key' => to_team_key.to_s }
    end

    def positive_id(value)
      id = value.to_i
      id.positive? ? id : nil
    end

    def phase2_teams(phase2_data)
      Array(phase2_data.to_h['teams']).each_with_object({}) do |team, index|
        index[team['key']] = team if team.is_a?(Hash) && team['key'].present? && !index.key?(team['key'])
      end
    end

    def pipeline_season_id(pipeline)
      pipeline.season&.id
    rescue ActiveRecord::RecordNotFound
      nil
    end

    private_class_method :phase2_teams, :pipeline_season_id

    #
    # = DataFix::BadgeTeamChange::Detector
    #
    # One #detect_all run (see the rule above): the badge entries, then batched queries for all of them.
    #
    class Detector
      # A season badge of a swimmer (enough for Maintenance::BadgeReferences.cups_by_badge).
      Row = Struct.new(:id, :swimmer_id, :team_id, :team_affiliation_id, :category_type_id, :team_name, :category_code,
                       :season_id, :season, keyword_init: true)

      def initialize(badges:, team_id_by_key:, season_id:, meeting_id:, source_path:, only_keys:, team_name_by_key:)
        @all_badges = Array(badges).grep(Hash)
        @team_id_by_key = team_id_by_key.to_h
        @team_name_by_key = team_name_by_key.to_h
        @season_id = season_id.to_i
        @meeting_id = BadgeTeamChange.positive_id(meeting_id)
        @source_path = source_path.to_s.presence
        @only_keys = only_keys&.to_set(&:to_s)
      end

      def call
        return {} unless @season_id.positive?

        entries = detectable_entries
        return {} if entries.empty?

        rows_by_swimmer = season_badges(entries.map { |entry| entry['swimmer_id'].to_i }.uniq)
        plans = entries.filter_map { |entry| plan_for(entry, rows_by_swimmer[entry['swimmer_id'].to_i]) }
        return {} if plans.empty?

        facts = load_facts(plans.filter_map { |plan| plan[:from] }, plans)
        plans.to_h { |plan| [plan[:key], detection_for(plan, facts)] }
      end

      private

      # The entries to detect: a swimmer key and id, in +only_keys+ when given (first entry per key).
      def detectable_entries
        @all_badges.select { |badge| badge['swimmer_key'].present? && badge['swimmer_id'].to_i.positive? }
                   .uniq { |badge| BadgeTeamChange.key_for(badge) }
                   .select { |badge| @only_keys.nil? || @only_keys.include?(BadgeTeamChange.key_for(badge)) }
      end

      def target_team_id(badge)
        team_key = badge['team_key']
        return BadgeTeamChange.positive_id(@team_id_by_key[team_key]) if team_key.present? && @team_id_by_key.key?(team_key)

        BadgeTeamChange.positive_id(badge['team_id'])
      end

      # { swimmer_id => [Row] } of the import season: ONE query (teams and categories joined).
      def season_badges(swimmer_ids)
        GogglesDb::Badge.unscoped
                        .joins('LEFT JOIN teams ON teams.id = badges.team_id LEFT JOIN category_types ON category_types.id = badges.category_type_id')
                        .where(season_id: @season_id, swimmer_id: swimmer_ids).order('badges.id')
                        .pluck('badges.id', 'badges.swimmer_id', 'badges.team_id', 'badges.team_affiliation_id', 'badges.category_type_id',
                               'teams.editable_name', 'teams.name', 'category_types.code')
                        .map do |id, swimmer_id, team_id, affiliation_id, category_type_id, editable_name, name, code|
                          Row.new(id:, swimmer_id:, team_id:, team_affiliation_id: affiliation_id, category_type_id:,
                                  team_name: editable_name.presence || name, category_code: code, season_id: @season_id)
                        end
                        .group_by(&:swimmer_id)
      end

      # nil when the entry has no team change, else { key:, entry:, to_team_id:, candidates:, from: }.
      def plan_for(entry, rows)
        return if rows.blank?

        to_team_id = target_team_id(entry)
        return if to_team_id && rows.any? { |row| row.team_id == to_team_id }

        { key: BadgeTeamChange.key_for(entry), entry:, to_team_id:, candidates: rows, from: rows.one? ? rows.first : nil }
      end

      # Batched DB facts of the old badges (and the target team names).
      def load_facts(from_rows, plans)
        ids = from_rows.map(&:id).uniq
        facts = { references: {}, meeting_results: {}, cups: {}, staged: Hash.new { |hash, key| hash[key] = [] }, team_names: team_names(plans) }
        return facts if ids.empty?

        season = GogglesDb::Season.find_by(id: @season_id)
        from_rows.each { |row| row.season = season }
        facts[:references] = Maintenance::BadgeReferences.outside_meeting(ids, meeting_id: @meeting_id, phase_file_path: @source_path)
        facts[:meeting_results] = Maintenance::BadgeReferences.meeting_mir_counts(ids, meeting_id: @meeting_id)
        facts[:cups] = Maintenance::BadgeReferences.cups_by_badge(from_rows)
        load_staged!(facts[:staged], ids)
        facts
      end

      # The staging rows of this source pointing to the old badges: { badge_id => [{ swimmer_key:, team_key:, relay: }] }.
      def load_staged!(staged, ids)
        return unless @source_path

        GogglesDb::DataImportMeetingIndividualResult.where(phase_file_path: @source_path, badge_id: ids)
                                                    .pluck(:badge_id, :swimmer_key, :team_key)
                                                    .each { |id, swimmer_key, team_key| staged[id] << { swimmer_key:, team_key:, relay: false } }
        GogglesDb::DataImportMeetingRelaySwimmer.where(phase_file_path: @source_path, badge_id: ids)
                                                .pluck(:badge_id, :swimmer_key)
                                                .each { |id, swimmer_key| staged[id] << { swimmer_key:, team_key: nil, relay: true } }
      end

      # { team_id => name } of the existing target teams without a Phase 2 name.
      def team_names(plans)
        ids = plans.select { |plan| plan[:to_team_id] && @team_name_by_key[plan[:entry]['team_key']].blank? }.pluck(:to_team_id).uniq
        return {} if ids.empty?

        GogglesDb::Team.unscoped.where(id: ids).pluck(:id, :editable_name, :name).to_h { |id, editable_name, name| [id, editable_name.presence || name] }
      end

      def detection_for(plan, facts)
        entry = plan[:entry]
        from = plan[:from]
        references = from ? facts[:references].fetch(from.id, {}) : {}
        cups = from ? facts[:cups].fetch(from.id, []) : []
        blockers = blockers_for(plan, references:, cups:, staged: from ? facts[:staged][from.id] : [])
        meeting_results = from ? facts[:meeting_results][from.id].to_i : 0
        movable = blockers.empty?
        detection = {
          'swimmer_key' => entry['swimmer_key'], 'team_key' => entry['team_key'], 'swimmer_id' => entry['swimmer_id'].to_i,
          'season_id' => @season_id, 'to_team_id' => plan[:to_team_id],
          'to_team_name' => @team_name_by_key[entry['team_key']].presence || facts[:team_names][plan[:to_team_id]] || entry['team_key'],
          'candidate_badge_ids' => plan[:candidates].map(&:id).sort,
          'candidates' => plan[:candidates].map do |row|
            { 'badge_id' => row.id, 'team_id' => row.team_id, 'team_name' => row.team_name, 'category_code' => row.category_code }
          end,
          'from_badge_id' => from&.id, 'from_team_id' => from&.team_id, 'from_team_name' => from&.team_name,
          'from_team_affiliation_id' => from&.team_affiliation_id, 'from_category_type_id' => from&.category_type_id,
          'from_category_code' => from&.category_code, 'meeting_results' => meeting_results, 'references' => references,
          'goggle_cups' => cups.map { |cup| { 'id' => cup.id, 'description' => cup.description } },
          'blockers' => blockers, 'movable' => movable, 'default_action' => movable && meeting_results.positive? ? 'move' : 'create'
        }
        BadgeTeamChange.apply_choice(detection, entry[CHOICE_KEY])
      end

      def blockers_for(plan, references:, cups:, staged:)
        return ['ambiguous'] unless plan[:from]

        blockers = []
        blockers << 'used_elsewhere' if references.any?
        blockers << 'goggle_cup' if cups.any?
        blockers << 'used_by_this_import' if used_by_this_import?(plan, staged)
        blockers
      end

      # Another phase3 entry uses the old badge (its badge_id, or the same swimmer targeting the old team), or a
      # staging row of this source points to it for another row (any staged relay swimmer).
      def used_by_this_import?(plan, staged)
        from = plan[:from]
        entry = plan[:entry]
        others = @all_badges.reject { |badge| BadgeTeamChange.key_for(badge) == plan[:key] }
        return true if others.any? { |badge| BadgeTeamChange.positive_id(badge['badge_id']) == from.id }
        return true if others.any? { |badge| badge['swimmer_id'].to_i == from.swimmer_id && target_team_id(badge) == from.team_id }

        staged.any? do |row|
          row[:relay] || !DataFix::SwimmerKey.swimmer_key_match?(row[:swimmer_key], entry['swimmer_key'], entry['swimmer_key']) ||
            !row[:team_key].to_s.casecmp?(entry['team_key'].to_s)
        end
      end
    end
  end
end
