# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::Profile
  #
  # One layout profile: the small declarative description of a family of result PDFs that drives the RecordReader
  # (a YAML file under +profiles/+, or a Hash, e.g. an LLM answer parsed from JSON). The keys form a closed schema
  # (Profile::Schema): an unknown key raises Profile::Invalid with its key path.
  #
  # Profiles hold no cell-content regexps (the types of the values come from Tokens): regexps only for detection,
  # section titles, ignored lines, the meeting header, the lap label and the packed lap token (a whole word holding
  # one lap, +record.continuation.laps.token+). Every regexp is compiled with a match timeout
  # (REGEXP_TIMEOUT); use Profile.match to apply one (a timeout counts as no match).
  #
  #   profile = PdfResults::Profile.load('app/strategies/pdf_results/profiles/fin.yml')
  #   profile.labels    # => { 'POS' => { field: :rank }, 'ARRIVO' => { field: :timing, align: :right }, ... }
  #   profile.lap_label # => /^(?<len>\d{2,4}) ?m$/
  #
  class Profile
    # Raised by Profile.load / Profile.from_hash on a profile that does not fit the schema.
    class Invalid < StandardError; end

    REGEXP_TIMEOUT = 0.25

    # One section rule: +kind+ is :event, :category, :heat, :unranked, :ranking (the title of a team ranking table) or
    # :skip (the heading of a table holding no results);
    # +pattern+ a Regexp, or nil for an event title recognised by Titles.event.
    SectionRule = Data.define(:kind, :pattern) do
      def event_title? = pattern.nil?
    end

    # Loads and validates the profile at +path+.
    def self.load(path)
      from_hash(YAML.safe_load_file(path.to_s))
    rescue Psych::Exception => e
      raise Invalid, "#{File.basename(path.to_s)}: #{e.message}"
    end

    # Validates +hash+ (string or symbol keys) and returns a Profile.
    def self.from_hash(hash) = new(Schema.validate!(hash))

    # MatchData of +regexp+ on +text+, or nil (also on a regexp timeout).
    def self.match(regexp, text)
      regexp&.match(text.to_s)
    rescue Regexp::TimeoutError
      nil
    end

    attr_reader :id, :name, :version, :labels, :lap_label, :sections, :ignore, :skip_pages

    def initialize(data)
      @data = data.freeze
      @id = data['id']
      @name = data['name']
      @version = data['version']
      @labels = build_labels(data.dig('header', 'labels')).freeze
      @lap_label = compile(data.dig('header', 'lap_labels'))
      @sections = build_sections(data['sections'] || {}).freeze
      @ignore, @skip_pages, @drop = [data['ignore'], data['skip_pages'], data.dig('record', 'drop')].map { |list| compile_all(list) }
    end

    # The validated profile as a Hash with string keys (what Profile.from_hash accepts).
    def to_h = @data

    def header_labels = Array(@data.dig('detect', 'header_labels'))

    # :even when the printed laps divide the event's distance evenly whatever their lap labels say (GoAndSwim prints a
    # 50 m grid of labels, but an 800 m in a 50 m pool every 100 m: RecordReader::Laps), else nil (the labels decide).
    def lap_spacing = @data.dig('header', 'lap_spacing')&.to_sym
    def page_text = @page_text ||= Array(@data.dig('detect', 'page_text')).map { |source| compile(source) }
    def footer_text = @footer_text ||= Array(@data.dig('detect', 'footer_text')).map { |source| compile(source) }

    def meeting_name_lines = @data.dig('meeting', 'name_lines') || 0
    def meeting_pool = @meeting_pool ||= compile(@data.dig('meeting', 'pool'))
    def meeting_place_date = @meeting_place_date ||= compile(@data.dig('meeting', 'place_date'))

    # Fields whose band may hold the value that starts a record (default: rank).
    def anchor_fields = symbols(@data.dig('record', 'anchor')).presence || [:rank]

    # True for a word of a record that carries nothing and is dropped wherever it is (+record.drop+: GoAndSwim prints
    # ",0" before the points of every row), so it is neither a value nor an unused word.
    def dropped_word?(text) = @drop.any? { |pattern| self.class.match(pattern, text) }
    def dropped_words(words) = words.select { |word| dropped_word?(word.text) }

    # Fields a trailing typed word of a text cell may be moved into although the header prints no column for them
    # (+record.peel+: GoAndSwim prints the nation after the name, NIAGARA before the team or under the year, with no
    # label): RecordReader::FieldSheet#peel, RecordReader::LineCells::LooseNation.
    def peel_fields = symbols(@data.dig('record', 'peel'))

    # True when a nation code is read although the header has no column for it (RecordReader::LineCells::LooseNation).
    def loose_nation? = peel_fields.include?(:nation_or_category)

    # Fields whose band may hold a status token instead of a value (default: timing).
    def status_fields = symbols(@data.dig('record', 'status_in')).presence || [:timing]

    # The continuation rule for +key+ (:laps, :text or :note) as a Symbol, or nil (:token for packed lap tokens, see
    # #lap_token).
    def continuation(key)
      rule = @data.dig('record', 'continuation', key.to_s)
      rule.is_a?(Hash) ? :token : rule&.to_sym
    end

    # The packed lap token Regexp (+record.continuation.laps.token+), or nil.
    def lap_token
      return @lap_token if defined?(@lap_token)

      laps = @data.dig('record', 'continuation', 'laps')
      @lap_token = laps.is_a?(Hash) ? compile(laps['token']) : nil
    end

    # MatchData of the packed lap token regexp on +text+, or nil.
    def lap_token_match(text) = lap_token && self.class.match(lap_token, text)

    # The labels of the team ranking table (+sections.ranking.table+, the shape of #labels), or nil.
    def ranking_labels
      return @ranking_labels if defined?(@ranking_labels)

      @ranking_labels = @data.dig('sections', 'ranking', 'table')&.then { |table| build_labels(table).freeze }
    end

    # The header label telling a relay table (relay.when.header_has), or nil.
    def relay_label = @data.dig('relay', 'when', 'header_has')

    # True when the header +bands+ (Geometry::ColumnBands) hold the relay label (+relay.when.header_has+).
    def relay_header?(bands)
      label = relay_label && Geometry::LabelMatcher.normalize(relay_label)
      label && bands.label_bands.any? { |band| Geometry::LabelMatcher.normalize(band.key) == label }
    end

    def relay_swimmer_count = @data.dig('relay', 'swimmer_rows', 'count') || 4
    def relay_swimmer_fields = symbols(@data.dig('relay', 'swimmer_rows', 'fields')).presence || %i[name year nation_or_category]
    # The word opening each relay swimmer row (+relay.swimmer_rows.marker+, GoAndSwim "~"), or nil: RecordReader::SwimmerRows.
    def relay_swimmer_marker = @data.dig('relay', 'swimmer_rows', 'marker')
    # (0.20.47) The word between two relay members printed on one line (+relay.swimmer_rows.separator+, DBMEETING "-"),
    # or nil: RecordReader::SwimmerRows.
    def relay_swimmer_separator = @data.dig('relay', 'swimmer_rows', 'separator')

    def default_gender = (@data.dig('defaults', 'gender') || 'from_event_or_category').to_sym
    def default_category = (@data.dig('defaults', 'category') || 'from_row_or_section').to_sym

    # The section rule of +kind+, or nil.
    def section(kind) = sections.find { |rule| rule.kind == kind }

    def to_s = "#{id} v#{version}"

    private

    def compile(source) = source && Regexp.new(source, timeout: REGEXP_TIMEOUT)

    # The frozen Array of the compiled regexps of +list+ (nil: none).
    def compile_all(list) = Array(list).map { |source| compile(source) }.freeze

    def symbols(value) = Array(value).map(&:to_sym)

    # { label => { field: Symbol, align: Symbol } } (align only when given), the shape ColumnBands.detect_all takes.
    def build_labels(labels)
      labels.to_h do |label, spec|
        spec = { 'field' => spec } unless spec.is_a?(Hash)
        options = { field: spec['field'].to_sym }
        options[:align] = spec['align'].to_sym if spec['align']
        [label, options.freeze]
      end
    end

    def build_sections(sections)
      sections.map do |kind, spec|
        SectionRule.new(kind: kind.to_sym, pattern: spec['match'] == 'event_title' ? nil : compile(spec['match']))
      end
    end
  end
end
