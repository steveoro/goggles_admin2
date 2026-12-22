# frozen_string_literal: true

module Health
  module ResultChecks
    #
    # = Health::ResultChecks::RelaysWithoutSwimmers ('results.relays_without_swimmers')
    #
    # Relay results with no swimmers: +meeting_relay_swimmers_count+ is 0 AND the relay has no row in
    # +meeting_relay_swimmers+. A relay whose counter and rows disagree (counter 0 with rows, or a counter above 0
    # with no rows) is not reported as such but counted apart ('counter_mismatches', first ids in
    # 'counter_mismatch_ids'): the meeting gets a row only when it has relays without any swimmer. (0.20.54) A relay
    # that did not start (Fix::StoredNoShows.timeless_no_show?: no time and an "NP" / "Assente" note) has no swimmers by
    # nature: left out.
    # One grouped query per season.
    #
    # Row payload: 'meeting_id', 'description', 'relays' (count), 'relay_ids' (first MAX_ITEMS_IN_PAYLOAD),
    # 'counter_mismatches', 'counter_mismatch_ids'.
    #
    class RelaysWithoutSwimmers < Base
      def rows
        by_meeting = relay_rows.reject { |row| no_show?(row) }.group_by { |row| row['meeting_id'] }
        descriptions = descriptions_of(by_meeting.keys)
        by_meeting.sort.filter_map do |mid, list|
          empty = list.select { |row| row['counter'].to_i.zero? && row['swimmers'].to_i.zero? }
          next if empty.empty?

          Row.new(meeting_id: mid, description: descriptions[mid], count: empty.size, severity: 'warning',
                  payload: payload_for(mid, descriptions[mid], empty, list - empty))
        end
      end

      private

      def no_show?(row) = Fix::StoredNoShows.timeless_no_show?(row['minutes'], row['seconds'], row['hundredths'], row['note'])

      # Relays where the counter or the swimmer rows are zero:
      # [{ 'meeting_id', 'id', 'counter', 'swimmers', 'minutes', 'seconds', 'hundredths', 'note' }].
      def relay_rows
        select_all(<<~SQL.squish)
          SELECT m.id AS meeting_id, r.id, r.meeting_relay_swimmers_count AS counter, COUNT(mrs.id) AS swimmers,
                 r.minutes, r.seconds, r.hundredths, r.disqualification_notes AS note
          FROM meeting_relay_results r #{Base::PROGRAM_JOINS}
          LEFT JOIN meeting_relay_swimmers mrs ON mrs.meeting_relay_result_id = r.id
          WHERE #{meeting_condition}
          GROUP BY m.id, r.id, r.meeting_relay_swimmers_count, r.minutes, r.seconds, r.hundredths, r.disqualification_notes
          HAVING swimmers = 0 OR counter = 0
          ORDER BY m.id, r.id
        SQL
      end

      def payload_for(mid, description, empty, mismatched)
        { 'meeting_id' => mid, 'description' => description, 'relays' => empty.size,
          'relay_ids' => empty.first(MAX_ITEMS_IN_PAYLOAD).pluck('id'),
          'counter_mismatches' => mismatched.size,
          'counter_mismatch_ids' => mismatched.first(MAX_ITEMS_IN_PAYLOAD).pluck('id') }
      end
    end
  end
end
