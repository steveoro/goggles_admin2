# frozen_string_literal: true

module Health
  module ResultChecks
    #
    # = Health::ResultChecks::EmptyPrograms ('results.empty_programs')
    #
    # Meeting programs with no individual results, no relay results and no meeting entries (what is left of a program
    # whose results were moved or deleted). One query per season (anti-joins on the program id).
    #
    # Row payload: 'meeting_id', 'description', 'programs' (count), 'program_ids' (all ids, capped),
    # 'items' (first MAX_ITEMS_IN_PAYLOAD: 'id', 'event', 'session_order', 'category', 'gender').
    #
    class EmptyPrograms < Base
      def rows
        by_meeting = program_rows.group_by { |row| row['meeting_id'] }
        descriptions = descriptions_of(by_meeting.keys)
        by_meeting.sort.map do |mid, list|
          Row.new(meeting_id: mid, description: descriptions[mid], count: list.size, severity: 'info',
                  payload: { 'meeting_id' => mid, 'description' => descriptions[mid], 'programs' => list.size,
                             'program_ids' => list.first(MAX_ITEMS_IN_PAYLOAD * 5).map { |row| row['id'] },
                             'items' => list.first(MAX_ITEMS_IN_PAYLOAD).map { |row| item_of(row) } })
        end
      end

      private

      def program_rows
        select_all(<<~SQL.squish)
          SELECT m.id AS meeting_id, mp.id, ms.session_order, et.code AS event, ct.code AS category, gt.code AS gender
          FROM meeting_programs mp
          INNER JOIN meeting_events me ON me.id = mp.meeting_event_id
          INNER JOIN meeting_sessions ms ON ms.id = me.meeting_session_id
          INNER JOIN meetings m ON m.id = ms.meeting_id
          LEFT JOIN event_types et ON et.id = me.event_type_id
          LEFT JOIN category_types ct ON ct.id = mp.category_type_id
          LEFT JOIN gender_types gt ON gt.id = mp.gender_type_id
          WHERE #{meeting_condition}
            AND NOT EXISTS (SELECT 1 FROM meeting_individual_results r WHERE r.meeting_program_id = mp.id)
            AND NOT EXISTS (SELECT 1 FROM meeting_relay_results r WHERE r.meeting_program_id = mp.id)
            AND NOT EXISTS (SELECT 1 FROM meeting_entries e WHERE e.meeting_program_id = mp.id)
          ORDER BY m.id, mp.id
        SQL
      end

      def item_of(row)
        row.slice('id', 'session_order', 'event', 'category', 'gender')
      end
    end
  end
end
