# frozen_string_literal: true

module DataFix
  module Verdicts
    #
    # = DataFix::Verdicts::Phase3 (swimmers + badges)
    #
    # Blocked: a new swimmer without gender, year of birth or category (it can't be created); a badge whose team
    # key is missing from phase 2. Review: per DataFix::ReviewRules.swimmer_needs_review? (duplicate badges and badge
    # team changes are computed in memory, as the review page does); a badge team change without a valid choice of
    # the operator (also when the swimmer is confirmed); more than 40% new swimmers; relay legs still to enrich.
    # Counts 'badge_team_changes' (every team change, resolved or not) and 'badge_moves' (effective action 'move').
    # A new swimmer printed under two keys (DataFix::SharedSwimmerIds#annotate_same_swimmers!: 'same_swimmer_as', e.g.
    # a team name cut at two widths) counts and is listed once among the new swimmers; two keys of one swimmer on two
    # spellings of the same Phase 2 team never make a shared id.
    #
    class Phase3 < Base
      PHASE = 3

      protected

      def check # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity
        swimmers = Array(data['swimmers']).map(&:dup)
        DataFix::Phase3Harmonizer.annotate_swimmer_badge_duplicates!(swimmers)
        DataFix::SharedSwimmerIds.annotate_same_swimmers!(swimmers, team_ids:)
        team_changes = DataFix::Phase3Harmonizer.annotate_badge_team_changes!(swimmers, DataFix::BadgeTeamChange.for_pipeline(pipeline))

        incomplete = swimmers.select { |swimmer| DataFix::ReviewRules.incomplete_new_swimmer?(swimmer) }
        blocked!(:new_swimmer_incomplete, count: incomplete.size, details: incomplete.pluck('key'))
        # (0.20.35) two new swimmers that may be one: a duplicate swimmer, or a commit the DB key 'name_and_year' refuses
        twins = DataFix::SharedSwimmerIds.new_swimmer_twins(swimmers, team_ids:)
        blocked!(:new_swimmer_twins, count: twins.size, details: twins)
        team_keys = Array(pipeline.phase_data(2)['teams']).to_set { |team| team['key'] }
        orphan_badges = Array(data['badges']).reject { |badge| badge['team_key'].present? && team_keys.include?(badge['team_key']) }
        blocked!(:badge_team_missing, count: orphan_badges.size, details: orphan_badges.pluck('team_key').uniq) if pipeline.phase_exists?(2)

        pending_changes = swimmers.select { |swimmer| DataFix::ReviewRules.badge_team_change_pending?(swimmer) }
        review!(:badge_team_changes, count: pending_changes.size, details: pending_changes.pluck('key'))
        review_rows = swimmers.select { |swimmer| DataFix::ReviewRules.swimmer_needs_review?(swimmer) } - incomplete
        review!(:swimmers_review, count: review_rows.size, details: review_rows.pluck('key'))
        shared = shared_swimmer_ids(swimmers)
        review!(:shared_swimmer_ids, count: shared.size, details: shared)
        review!(:too_many_new_swimmers) if DataFix::ReviewRules.too_many_new_swimmers?(swimmers)
        review!(:relay_enrichment, count: relay_enrichment_count)

        new_rows = swimmers.select { |swimmer| swimmer['swimmer_id'].blank? && swimmer['same_swimmer_as'].blank? }
        counts.merge!('swimmers' => swimmers.size, 'matched' => swimmers.size - new_rows.size, 'new' => new_rows.size,
                      'review' => review_rows.size, 'badges' => Array(data['badges']).size,
                      'confirmed' => swimmers.count { |swimmer| DataFix::ReviewRules.confirmed?(swimmer) },
                      'badge_team_changes' => team_changes[:moves] + team_changes[:creates], 'badge_moves' => team_changes[:moves])
        new_entities['swimmers'] = swimmers.select { |swimmer| swimmer['same_swimmer_as'].blank? && DataFix::ReviewRules.confidently_new_swimmer?(swimmer) }
                                           .map { |swimmer| DataFix::ReviewRules.new_swimmer_entry(swimmer) }
      end

      private

      # The existing swimmer ids held by two different swimmers of the source (DataFix::SharedSwimmerIds: twins,
      # homonyms, a loose match), as "<id>: <key> + <key>", while one of their cards is not confirmed (confirming them
      # all says it is one swimmer printed under two names).
      def shared_swimmer_ids(swimmers)
        DataFix::SharedSwimmerIds.groups(swimmers, team_ids:).filter_map do |swimmer_id, entries|
          "#{swimmer_id}: #{entries.pluck('key').join(' + ')}" unless entries.all? { |entry| DataFix::ReviewRules.confirmed?(entry) }
        end
      end

      # Phase 2 team key => bound team id.
      def team_ids
        @team_ids ||= DataFix::SharedSwimmerIds.team_ids_for(pipeline.phase_data(2)['teams'])
      end

      # Relay legs still lacking data (same filter as the review page, new-only legs hidden).
      def relay_enrichment_count
        return pipeline.relay_enrichment_count unless pipeline.relay_enrichment_count.nil?

        detector = ::Phase3::RelayEnrichmentDetector.new(
          source_path: pipeline.source_path, phase3_swimmers: Array(data['swimmers']), season: pipeline.season,
          meeting_date: pipeline.meeting_date, categories_cache: pipeline.categories_cache
        )
        DataFix::RelayEnrichmentFilter.filter_relay_enrichment_summary(detector.detect, false, data).size
      rescue StandardError => e
        Rails.logger.warn("[DataFix::Verdicts::Phase3] relay enrichment check skipped: #{e.message}")
        0
      end
    end
  end
end
