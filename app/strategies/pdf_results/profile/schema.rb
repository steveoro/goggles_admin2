# frozen_string_literal: true

module PdfResults
  class Profile
    #
    # = PdfResults::Profile::Schema
    #
    # The closed schema of a layout profile (see Profile): every key a profile may hold, with its type. A key the schema
    # does not list, a value of the wrong type, a regexp that does not compile or a missing required key raises
    # Profile::Invalid naming the key path ('header.labels.POS.colour').
    #
    # Node types (the leaf ones checked by Schema::Leaves): a Hash (closed object: key => node), [:list, node], [:enum, values], :string, :integer (positive),
    # :regexp (a String compiling to a Regexp), :field (one of FIELDS), :fields (a field or a list of fields),
    # :labels (label => field, or label => { field:, align: }), :section ({ match: 'event_title' | regexp }),
    # :ranking ({ match: regexp, table: labels of the TABLE_FIELDS }), :laps ('delta_row', or { token: regexp with the
    # named groups LAP_TOKEN_GROUPS }).
    #
    # Extensions of P8 (DBMEETING, Niagara):
    # - field 'region': a column of 3-letter regional codes ('TOS'), read so that a text printed over it (a DSQ note) is
    #   not taken for its value, then dropped (LT4 has no region);
    # - 'record.continuation.laps: { token: regexp }': packed lap tokens ('-50m00.35.21(35,21)': one word per lap with
    #   its length, cumulative time and delta; groups +len+ and +timing+ required, +delta+ optional); see RecordReader;
    # - 'sections.ranking: { match:, table: }': a team ranking table (its title, then a header of the +table+ labels
    #   with the fields rank, team, score, ignore), read into Records::Document#team_rankings.
    #
    # Extension of 0.20.13 (FICR "Punteggio Master", "Classifica per Società"):
    # - 'sections.skip: { match: regexp }': the heading of a table that holds no results (an athletes' points ranking,
    #   a team ranking not read): its lines are taken whole and read as nothing, up to the next header block of the
    #   profile with a timing column (0.20.19: FIN prints a header of its own over each ranking table), the next event
    #   title printed without a time nor points, or a 'ranking' heading (RecordReader::SkipRule and PageWalker). Without it, the
    #   bands of the page before stay in force over such a table and its rows are read as results.
    #
    # Extension of 0.20.45 (FICR "Programma Manifestazione"):
    # - 'skip_pages: [regexp]': a line of a page that holds no results (the programme of a session, its start lists
    #   with the entry times, printed among the result pages): the whole page is read as nothing, a 'skipped' warning
    #   naming the line (RecordReader#read_page). Unlike 'sections.skip', its own event titles do not end it.
    #
    # Extension of 0.20.55 (the second NIAGARA layout: no label over the nation):
    # - 'record.peel: [nation_or_category]' reads a nation code the header has no column for wherever it is printed on
    #   the line: before the team, alone under another column (the year), or after the text
    #   (RecordReader::LineCells::LooseNation); a line printing one is a team line, never a DSQ note.
    #
    # Engine rules of P8, for every profile (no key: each documented where it lives):
    # - the title of the current event or the heading of the current category printed again does not end an open record
    #   when the next line read goes on with it (packed laps): PageWalker;
    # - a line made only of packed lap tokens always goes on with the open record: PageWalker; the tokens are taken out
    #   of any record line before its cells are read: RecordBuilder, Laps, LapSolver::Paired (deltas in seconds past 59,
    #   Tokens.seconds_hundredths);
    # - a run of words (with a letter) printed within or after the timing column of a row with a status is its DSQ note;
    #   an 'NC' status with a note is a DSQ: LineCells, Assembler; a run with no letter never joins a text column;
    # - an out-of-race marker ('fc', 'FG') in the rank column or past the points, or (0.20.51) the "0)" rank of a guest
    #   row: FieldTypes, Tokens.out_of_race?, Tokens.zero_rank?;
    # - a word that joins no cell, right before a text band, starts a cell of that band when the bands are refined
    #   (Niagara relay names start far left of their 'Società' label): Geometry::BandLayout, ColumnBands;
    # - a word of a text column reaching into a typed column moves there only when a label of that column is still free
    #   on the line: LineCells::Straddle;
    # - ranks printed as "1)", scores with thousands dots ("75.057,25"): Tokens;
    # - the meeting name lines skip section headings and event titles: RecordReader::MeetingReader;
    # - a lap value is grounded by a number printed inside a word: Validation::ResultChecks.
    #
    # Engine rules of P7 (FICR), for every profile (no schema key added; each documented where it lives):
    # - a timing in brackets ("(37.08)") in a lap band is a lap delta, read without them; an empty "()" is dropped:
    #   Tokens.bracketed_timing, LineCells, Laps;
    # - a value the timing column rejects goes to a label stacked under the timing one that takes it (FINA points
    #   under 'Arrivo'): LineCells;
    # - with no time in the timing column, the time printed under the lap label of the full distance is the final
    #   time (a disqualified FICR row): Laps#full_distance_word, RecordBuilder;
    # - a note right-aligned to the margin, starting between the column left of the timing one and the timing column,
    #   is held as a note; lettered words of an ignore column join the note they go on with: LineCells::Spilling;
    # - a text-only line starting where the text above it in the same column starts is wrapped text, not a DSQ note;
    #   a line holding a note past the timing column keeps the rest as text: RecordBuilder;
    # - relay swimmer rows need a swimmer-field value in a swimmer-field column or standing apart at the end of the name;
    #   a line of swimmer-field values only completes the last swimmer row (the FICR year line); a word touching the
    #   column on its left that takes it is placed without a spill note: SwimmerRows, LineCells::Spilling; with
    #   +relay.swimmer_rows.marker+ (GoAndSwim "~") a swimmer row opens with the marker instead, the lines up to the
    #   next one continue its name, and the swimmer-field values pair with the swimmers in print order;
    # - a relay whose header has no relay-name column takes the name printed on its relay row as relay name: Assembler;
    # - a swim printed twice in one listing is kept once, preferring the heading that tells the gender; listings merge
    #   only when the laps both print agree, the gendered heading giving category and gender: EventBook;
    # - a category-ranked row with no printed rank tied (same time, category, gender) with the row before it takes its
    #   ranking: Lt4Writer::Events.
    #
    module Schema
      FIELDS = %w[rank lane heat heat_rank name relay_name team year nation category nation_or_category timing score
                  badge_code region ignore].freeze
      TABLE_FIELDS = %w[rank team score ignore].freeze
      LAP_TOKEN_GROUPS = %w[len timing].freeze

      TREE = {
        'id' => :string, 'name' => :string, 'version' => :integer,
        'detect' => { 'header_labels' => [:list, :string], 'page_text' => [:list, :regexp], 'footer_text' => [:list, :regexp] },
        'meeting' => { 'name_lines' => :integer, 'pool' => :regexp, 'place_date' => :regexp },
        'header' => { 'labels' => :labels, 'lap_labels' => :regexp, 'lap_spacing' => [:enum, %w[even]] },
        'sections' => { 'event' => :section, 'category' => :section, 'heat' => :section, 'unranked' => :section, 'ranking' => :ranking,
                        'skip' => :section },
        'ignore' => [:list, :regexp], 'skip_pages' => [:list, :regexp],
        'record' => {
          'anchor' => :fields, 'status_in' => :fields, 'drop' => [:list, :regexp], 'peel' => :fields,
          'continuation' => { 'laps' => :laps, 'text' => [:enum, %w[append]], 'note' => [:enum, %w[dsq_reason]],
                              'stacked' => [:enum, %w[by_values]] }
        },
        'relay' => { 'when' => { 'header_has' => :string },
                     'swimmer_rows' => { 'count' => :integer, 'fields' => :fields, 'marker' => :string, 'separator' => :string } },
        'defaults' => {
          'gender' => [:enum, %w[from_event_or_category from_category none]],
          'category' => [:enum, %w[from_row_or_section from_row none]]
        }
      }.freeze

      REQUIRED = %w[id name version detect header record].freeze
      LABEL_KEYS = %w[field align].freeze
      ALIGNS = %w[left right].freeze

      extend Leaves

      module_function

      # Raises Profile::Invalid unless +hash+ (string or symbol keys) fits the schema; returns it with string keys.
      def validate!(hash)
        data = stringify(hash)
        raise Invalid, 'a profile must be a mapping' unless data.is_a?(Hash)

        missing = REQUIRED - data.keys
        raise Invalid, "missing key(s): #{missing.join(', ')}" if missing.any?

        check(data, TREE, [])
        data
      end

      def stringify(value)
        case value
        when Hash then value.to_h { |key, item| [key.to_s, stringify(item)] }
        when Array then value.map { |item| stringify(item) }
        when Symbol then value.to_s
        else value
        end
      end

      def check(value, node, path)
        case node
        when Hash then check_object(value, node, path)
        when Array then node.first == :list ? check_list(value, node.last, path) : check_enum(value, node.last, path)
        else send(:"check_#{node}", value, path)
        end
      end

      def check_object(value, node, path)
        fail!(path, 'must be a mapping') unless value.is_a?(Hash)
        value.each do |key, item|
          fail!(path + [key], 'is not a profile key') unless node.key?(key)
          check(item, node[key], path + [key])
        end
      end

      def check_list(value, node, path)
        fail!(path, 'must be a list') unless value.is_a?(Array)
        value.each_with_index { |item, index| check(item, node, path + [index.to_s]) }
      end

      def check_fields(value, path)
        value.is_a?(Array) ? check_list(value, :field, path) : check_field(value, path)
      end

      # +fields+: the fields a label may name (a ranking table takes fewer).
      def check_labels(value, path, fields: FIELDS)
        fail!(path, 'must be a non-empty mapping') unless value.is_a?(Hash) && value.any?
        value.each do |label, spec|
          next check_label_field(spec, path + [label], fields) unless spec.is_a?(Hash)

          unknown = (spec.keys - LABEL_KEYS).first
          fail!(path + [label, unknown], 'is not a profile key') if unknown
          check_label_field(spec['field'], path + [label, 'field'], fields)
          check_enum(spec['align'], ALIGNS, path + [label, 'align']) if spec.key?('align')
        end
      end

      def check_section(value, path)
        fail!(path, 'must be a mapping with a match') unless value.is_a?(Hash) && value.key?('match')
        fail!(path + [(value.keys - ['match']).first], 'is not a profile key') if value.keys != ['match']
        check_regexp(value['match'], path + ['match']) unless value['match'] == 'event_title'
      end

      def check_ranking(value, path)
        fail!(path, 'must be a mapping with a match and a table') unless value.is_a?(Hash) && (%w[match table] - value.keys).empty?
        fail!(path + [(value.keys - %w[match table]).first], 'is not a profile key') if value.size > 2
        check_regexp(value['match'], path + ['match'])
        check_labels(value['table'], path + ['table'], fields: TABLE_FIELDS)
      end

      def check_laps(value, path)
        return check_enum(value, %w[delta_row], path) unless value.is_a?(Hash)

        fail!(path + [(value.keys - ['token']).first], 'is not a profile key') if value.keys != ['token']
        check_regexp(value['token'], path + ['token'])
        missing = LAP_TOKEN_GROUPS - Regexp.new(value['token']).names
        fail!(path + ['token'], "needs the named group(s) #{missing.join(', ')}") if missing.any?
      end

      private_class_method :stringify, :check, :check_object, :check_list, :check_fields, :check_labels, :check_section,
                           :check_ranking, :check_laps
    end
  end
end
