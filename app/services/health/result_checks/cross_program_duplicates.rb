# frozen_string_literal: true

module Health
  module ResultChecks
    #
    # = Health::ResultChecks::CrossProgramDuplicates ('results.cross_program_duplicates')
    #
    # One swimmer with two or more individual results in the same meeting event (same session and event type) under
    # different meeting programs, i.e. under different categories or genders. A real swimmer has one category and one
    # gender in a meeting, so one of the rows is misplaced (a re-import of the meeting repairs it).
    # Two queries per season: the groups (grouped, counted), then the details of the first MAX_ITEMS_IN_PAYLOAD
    # groups of each meeting.
    #
    # Row payload: 'meeting_id', 'description', 'groups' (count), 'results' (count of results involved),
    # 'swimmers' (first groups: 'swimmer_id', 'swimmer_name', 'meeting_event_id', 'event', 'results' [id, program_id,
    # category, gender, time, rank, disqualified]).
    #
    class CrossProgramDuplicates < Base
      def rows
        groups = group_keys
        return [] if groups.empty?

        details = details_by_group(groups)
        names = swimmer_names(groups)
        descriptions = descriptions_of(groups.pluck('meeting_id').uniq)
        groups.group_by { |group| group['meeting_id'] }.sort.map do |mid, list|
          Row.new(meeting_id: mid, description: descriptions[mid], count: list.size, severity: 'error',
                  payload: payload_for(mid, descriptions[mid], list, details, names))
        end
      end

      private

      # [{ 'meeting_id', 'meeting_event_id', 'swimmer_id', 'results' }] of the swimmer / event pairs in 2+ programs.
      def group_keys
        select_all(<<~SQL.squish)
          SELECT m.id AS meeting_id, mp.meeting_event_id, r.swimmer_id, COUNT(*) AS results
          FROM meeting_individual_results r #{Base::PROGRAM_JOINS}
          WHERE #{meeting_condition} AND r.swimmer_id IS NOT NULL
          GROUP BY m.id, mp.meeting_event_id, r.swimmer_id
          HAVING COUNT(DISTINCT mp.id) > 1
          ORDER BY m.id, mp.meeting_event_id, r.swimmer_id
        SQL
      end

      def capped(groups)
        groups.group_by { |group| group['meeting_id'] }.values.flat_map { |list| list.first(MAX_ITEMS_IN_PAYLOAD) }
      end

      # { [meeting_event_id, swimmer_id] => [result Hash] } of the capped groups.
      def details_by_group(groups)
        pairs = capped(groups).map { |group| "(#{group['meeting_event_id'].to_i}, #{group['swimmer_id'].to_i})" }.join(', ')
        rows = select_all(<<~SQL.squish)
          SELECT r.id, r.swimmer_id, r.meeting_program_id, mp.meeting_event_id, r.rank, r.disqualified, #{total_sql} AS total,
                 ct.code AS category, gt.code AS gender, et.code AS event
          FROM meeting_individual_results r
          INNER JOIN meeting_programs mp ON mp.id = r.meeting_program_id
          INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
          INNER JOIN event_types et ON et.id = me.event_type_id
          LEFT JOIN category_types ct ON ct.id = mp.category_type_id
          LEFT JOIN gender_types gt ON gt.id = mp.gender_type_id
          WHERE (mp.meeting_event_id, r.swimmer_id) IN (#{pairs})
          ORDER BY r.id
        SQL
        rows.group_by { |row| [row['meeting_event_id'], row['swimmer_id']] }
      end

      def swimmer_names(groups)
        GogglesDb::Swimmer.where(id: capped(groups).pluck('swimmer_id').uniq).pluck(:id, :complete_name).to_h
      end

      def payload_for(mid, description, list, details, names)
        { 'meeting_id' => mid, 'description' => description, 'groups' => list.size, 'results' => list.sum { |group| group['results'].to_i },
          'swimmers' => list.first(MAX_ITEMS_IN_PAYLOAD).map { |group| group_payload(group, details, names) } }
      end

      def group_payload(group, details, names)
        results = details.fetch([group['meeting_event_id'], group['swimmer_id']], [])
        { 'swimmer_id' => group['swimmer_id'], 'swimmer_name' => names[group['swimmer_id']],
          'meeting_event_id' => group['meeting_event_id'], 'event' => results.first&.fetch('event'),
          'results' => results.map { |row| result_payload(row) } }
      end

      def result_payload(row)
        { 'id' => row['id'], 'meeting_program_id' => row['meeting_program_id'], 'category' => row['category'],
          'gender' => row['gender'], 'time' => timing_label(row['total']), 'rank' => row['rank'],
          'disqualified' => row['disqualified'].to_i.positive? }
      end
    end
  end
end
