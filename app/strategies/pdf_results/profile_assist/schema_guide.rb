# frozen_string_literal: true

module PdfResults
  class ProfileAssist
    #
    # = PdfResults::ProfileAssist::SchemaGuide
    #
    # The profile schema as the LLM reads it: every key path of Profile::Schema::TREE with its type and ONE description
    # (DESCRIPTIONS), then the column fields (FIELD_DESCRIPTIONS). The text is generated from the schema, so a key added
    # to the schema without a description here is caught by the spec of this module (missing_paths).
    #
    module SchemaGuide
      DESCRIPTIONS = {
        'id' => 'profile id (given: keep it as is)',
        'name' => 'human name of the layout family ("FICR results")',
        'version' => 'positive integer, 1 for a new profile',
        'detect' => 'how a page is recognised: a footer_text hit alone qualifies; else a page_text hit plus every header label',
        'detect.header_labels' => 'labels printed in the table header (case-sensitive substrings), the most distinctive 3-4',
        'detect.page_text' => 'anchored regexps of a line printed on most pages ("^Risultati$")',
        'detect.footer_text' => 'anchored regexps of the footer or credit line of the software that printed the PDF',
        'meeting' => 'where the meeting header is read on page 1',
        'meeting.name_lines' => 'how many lines at the top of page 1 make the meeting name',
        'meeting.pool' => 'regexp with a named group "pool" (25 or 50) read from a header or footer line',
        'meeting.place_date' => 'regexp with the named groups "place" and "date" for the line printing them',
        'header' => 'the results table header',
        'header.labels' => 'label as printed => {"field": FIELD, "align": "left"|"right"} (or just FIELD); a label printed ' \
                           'twice on one line is keyed "LABEL#2"; every header word you do not need: field "ignore"',
        'header.lap_labels' => 'regexp of the lap column labels with a named group "len" ("^(?<len>\\d{2,4}) ?m$")',
        'header.lap_spacing' => '"even": the laps are spread evenly over the distance whatever their labels say (GoAndSwim prints ' \
                                'the 800 m laps every 100 m under 50 m labels)',
        'sections' => 'lines that are not result rows and set the context of the rows under them',
        'sections.event' => '{"match": "event_title"}: the engine reads the event titles itself ("50 m Stile Libero Femmine"); ' \
                            '{"match": regexp} only limits it to the lines matching the regexp',
        'sections.category' => '{"match": regexp with a named group "cat"} for category headings',
        'sections.heat' => '{"match": regexp with a named group "heat"} for heat headings ("Serie 3")',
        'sections.unranked' => '{"match": regexp} of the heading over unranked or disqualified rows',
        'sections.ranking' => '{"match": regexp of the team ranking title, "table": labels with fields rank, team, score, ignore}',
        'sections.skip' => '{"match": regexp} of the title of a table holding no results (an athletes\' points ranking, a team ' \
                           'ranking not read): its lines are read as nothing up to the next header with a timing column, event title or ' \
                           'ranking title',
        'ignore' => 'anchored regexps of the lines to skip everywhere (page furniture, legends, publication stamps)',
        'skip_pages' => 'anchored regexps of a line of a page that holds no results (a programme, start lists): the whole page is read as nothing',
        'record' => 'how one result record is read',
        'record.anchor' => 'field(s) whose cell starts a new record (usually ["rank"]; add "lane" when unranked rows have a lane only)',
        'record.status_in' => 'fields whose cell may hold a status instead of a value (["timing", "rank"]; add "heat_rank" when ' \
                              'the heat-position column may print "NP" / "SQ")',
        'record.drop' => 'anchored regexps of the words no field takes that are read as nothing (a ",0" printed before the points)',
        'record.peel' => 'fields a trailing word of a name may be moved into although the header has no column for them ' \
                         '(["nation_or_category"]: a nation code printed after the name, before the team or alone under ' \
                         'another column)',
        'record.continuation' => 'what the lines under a record row hold',
        'record.continuation.laps' => '"delta_row" (lap times on the row, deltas on the next line in the same columns) or ' \
                                      '{"token": regexp with the named groups len, timing (and delta) of one packed lap word}',
        'record.continuation.text' => '"append": text under a text column continues that cell (wrapped team names)',
        'record.continuation.note' => '"dsq_reason": text under a disqualified row is its reason',
        'record.continuation.stacked' => '"by_values": a text label stacked under another (team under name) starts on the line of ' \
                                         'the value stacked like it (points under time); text above that line continues the name',
        'relay' => 'relay tables',
        'relay.when' => 'when a table is a relay table',
        'relay.when.header_has' => 'the header label printed only over relay tables ("STAFFETTA")',
        'relay.swimmer_rows' => 'the rows of the relay swimmers under each relay row',
        'relay.swimmer_rows.count' => 'swimmers per relay (4)',
        'relay.swimmer_rows.fields' => 'fields printed on each swimmer row, left to right',
        'relay.swimmer_rows.separator' => 'the word between two members printed on one line ("-": DBMEETING "SURNAME Name (00 33 41) - ' \
                                          'SURNAME Name (00 40 66) - ..."); the lines of a relay starting left of the name column are its ' \
                                          'members, wrapped or not, the words in brackets (leg times) left out',
        'relay.swimmer_rows.marker' => 'the word opening each swimmer row ("~"): the lines up to the next one continue the name, ' \
                                       'the years pair with the swimmers in print order',
        'defaults' => 'how gender and category are found',
        'defaults.gender' => 'from_event_or_category | from_category | none',
        'defaults.category' => 'from_row_or_section | from_row | none'
      }.freeze

      FIELD_DESCRIPTIONS = {
        'rank' => 'final position (or a status: SQ, NP, RT...)', 'lane' => 'lane number', 'heat' => 'heat number',
        'heat_rank' => 'position within the heat', 'name' => 'swimmer name', 'relay_name' => 'relay team name',
        'team' => 'team name', 'year' => 'year of birth', 'nation' => 'nation code (ITA)', 'category' => 'category code (M45)',
        'nation_or_category' => 'a column holding a nation code or a category code',
        'timing' => 'final time', 'score' => 'points', 'badge_code' => 'federation badge code',
        'region' => 'regional code (TOS), dropped', 'ignore' => 'read and dropped'
      }.freeze

      module_function

      # The schema text of the prompt.
      def text
        lines = paths(Profile::Schema::TREE).map { |path, node| "- #{path} (#{type_of(node)}): #{DESCRIPTIONS.fetch(path, '')}" }
        fields = Profile::Schema::FIELDS.map { |field| "  #{field}: #{FIELD_DESCRIPTIONS.fetch(field, '')}" }
        required = Profile::Schema::REQUIRED.join(', ')
        "Keys (closed schema: any other key is refused; required: #{required}):\n#{lines.join("\n")}\nFIELD values:\n#{fields.join("\n")}"
      end

      # The schema key paths without a description, and the fields without one (both empty when the guide is complete).
      def missing_paths
        paths(Profile::Schema::TREE).map(&:first).reject { |path| DESCRIPTIONS.key?(path) } +
          Profile::Schema::FIELDS.reject { |field| FIELD_DESCRIPTIONS.key?(field) }.map { |field| "FIELD #{field}" }
      end

      # [[path, node], ...] depth first.
      def paths(tree, prefix = nil)
        tree.flat_map do |key, node|
          path = [prefix, key].compact.join('.')
          node.is_a?(Hash) ? [[path, node]] + paths(node, path) : [[path, node]]
        end
      end

      def type_of(node)
        case node
        when Hash then 'object'
        when Array then node.first == :enum ? "one of #{node.last.join(' | ')}" : "list of #{node.last}s"
        when :fields then 'FIELD or list of FIELDs'
        when :field then 'FIELD'
        when :labels, :section, :ranking, :laps then node.to_s.sub('labels', 'label map')
        else node.to_s
        end
      end
    end
  end
end
