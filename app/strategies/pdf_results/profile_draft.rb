# frozen_string_literal: true

module PdfResults
  #
  # = PdfResults::ProfileDraft
  #
  # A deterministic first draft of a layout profile (no LLM) for a result PDF that no profile matches, from its words
  # alone (Geometry::WordSource pages):
  #
  # 1. header (HeaderScan): the header lines found with a global label dictionary (Dictionary::LABELS: 'POS' / 'Cl.' =>
  #    rank, 'COGNOME E NOME' / 'Atleta' => name, 'ARRIVO' / 'Tempo' => timing...), labels kept as printed, a label
  #    printed twice on a line ('POS#2' => heat_rank), unknown header words as ignored labels, the lap labels;
  # 2. sections (SectionScan): event titles, category headings, heat headings, unranked headings;
  # 3. page furniture (Furniture): detection (footer / page text), meeting name lines, place and date, ignored lines;
  # 4. columns (ColumnScan): the labels checked against their cells, the anchor fields, the lap continuation;
  # 5. the relay block when a relay marker is printed ('STAFFETTA', 'Frazionista');
  # 6. SchemaFit: only what Profile::Schema accepts today, then Profile.from_hash.
  #
  # Whatever it could not infer is listed in Result#notes (for the operator and for the LLM prompt).
  #
  #   draft = PdfResults::ProfileDraft.call(pages, id: 'ficr')
  #   draft.profile # => { 'id' => 'ficr', 'name' => ..., 'detect' => ..., 'header' => ..., 'record' => ... }
  #   draft.notes   # => ["header word 'FINA' kept as an ignored label", ...]
  #
  class ProfileDraft
    Result = Data.define(:profile, :notes)

    DEFAULT_RELAY_SWIMMERS = 4
    # The labels of a draft that found no table header (to replace with the printed ones).
    PLACEHOLDER_LABELS = { 'POS' => { 'field' => 'rank' }, 'NOME' => { 'field' => 'name', 'align' => 'left' } }.freeze

    # - pages: Array<Array<Geometry::Word>>; id: the profile id; name: its name (default: from the id);
    # - known_profiles: the profiles whose detection patterns the draft must not reuse (default: ProfileRegistry.all).
    def self.call(pages, id:, name: nil, known_profiles: nil)
      new(pages, id:, name:, known_profiles:).call
    end

    def initialize(pages, id:, name: nil, known_profiles: nil)
      @lines_by_page = Array(pages).map { |words| Geometry::LineBuilder.call(Array(words)) }
      @id = id.to_s
      @name = name.presence || "Draft profile #{@id}"
      @known = known_profiles || ProfileRegistry.all
      @notes = []
    end

    def call
      header = HeaderScan.new(@lines_by_page).call
      @notes << 'no header line recognised: the labels need to be written by hand' if header.labels.empty?
      sections = SectionScan.new(@lines_by_page.flatten, header_lines: header.header_lines).call
      furniture = furniture_of(header, sections)
      columns = ColumnScan.new(@lines_by_page, labels: labels_with_unknown(header), lap_label: header.lap_label).call
      @notes.concat(sections.notes + furniture.notes + columns.notes)
      Result.new(profile: fitted(assemble(header, sections, furniture, columns)), notes: @notes.uniq)
    end

    private

    def furniture_of(header, sections)
      rules = sections.sections.values.filter_map { |spec| spec['match'] == 'event_title' ? nil : Regexp.new(spec['match']) }
      other = ->(line) { !Titles.event(line.text).nil? || rules.any? { |rule| Profile.match(rule, line.text) } }
      Furniture.new(@lines_by_page, header_lines: header.header_lines, other:, known_profiles: @known).call
    end

    # The dictionary labels plus the unknown header words (as ignored labels, typed later from their cells).
    def labels_with_unknown(header)
      unknown = header.unknown.reject { |text| header.labels.keys.any? { |label| same?(label, text) } }
      @notes.concat(unknown.map { |text| "header word '#{text}' not in the dictionary: kept as an ignored label" })
      header.labels.merge(unknown.index_with { [:ignore, nil] })
    end

    def same?(left, right) = Geometry::LabelMatcher.normalize(left) == Geometry::LabelMatcher.normalize(right)

    def assemble(header, sections, furniture, columns)
      {
        'id' => @id, 'name' => @name, 'version' => 1, 'detect' => detect_rule(header, sections, furniture),
        'meeting' => furniture.meeting,
        'header' => { 'labels' => label_specs(columns.labels), 'lap_labels' => header.lap_label }.compact,
        'sections' => sections.sections, 'ignore' => furniture.ignore,
        'record' => record_rule(columns), 'relay' => relay_rule(header, sections),
        'defaults' => {
          'gender' => SchemaFit.enum_value(%w[defaults gender], 'from_event_or_category'),
          'category' => SchemaFit.enum_value(%w[defaults category], 'from_row_or_section')
        }.compact
      }
    end

    # The furniture signatures and the main header labels; with no page text, the category heading when it is printed
    # on most pages (DBMEETING prints its credit line on the first page only).
    def detect_rule(header, sections, furniture)
      detect = furniture.detect.merge('header_labels' => header.main_labels)
      category = sections.sections.dig('category', 'match')
      if detect['page_text'].blank? && category && most_pages?(Regexp.new(category))
        detect['page_text'] = [category]
        @notes << 'the category heading doubles as the page text of the detection'
      end
      detect.compact_blank
    end

    def most_pages?(regexp)
      @lines_by_page.count { |lines| lines.any? { |line| Profile.match(regexp, line.text) } } >= Furniture::MIN_PAGE_SHARE * @lines_by_page.size
    end

    def label_specs(labels)
      labels.to_h do |label, (field, align)|
        [label, align ? { 'field' => field.to_s, 'align' => align.to_s } : { 'field' => field.to_s }]
      end
    end

    def record_rule(columns)
      fields = columns.labels.values.map(&:first)
      # (0.20.45) a heat-position column reads a status ("NP" / "SQ") only when status_in names it: a draft names it
      status_in = %i[timing rank heat_rank].select { |field| fields.include?(field) }
      continuation = {
        'laps' => columns.laps, 'text' => SchemaFit.enum_value(%w[record continuation text], 'append'),
        'note' => SchemaFit.enum_value(%w[record continuation note], 'dsq_reason')
      }.compact
      { 'anchor' => columns.anchor.map(&:to_s), 'status_in' => status_in.map(&:to_s), 'continuation' => continuation }.compact_blank
    end

    def relay_rule(header, sections)
      return unless header.relay_label

      fields = header.relay_fields.presence || %i[name year]
      { 'when' => { 'header_has' => header.relay_label },
        'swimmer_rows' => { 'count' => sections.relay_phases || DEFAULT_RELAY_SWIMMERS, 'fields' => fields.map(&:to_s) } }
    end

    # The draft through SchemaFit, then validated (an invalid branch is dropped with a note).
    def fitted(hash)
      dropped = []
      profile = SchemaFit.call(hash.compact, dropped)
      @notes.concat(dropped.map { |path| "'#{path}' left out: the profile schema does not accept it" })
      Profile.from_hash(profile)
      profile
    rescue Profile::Invalid => e
      @notes << "draft rejected by the schema (#{e.message}): only the header and the record rules are kept"
      placeholder(profile.slice('id', 'name', 'version', 'detect', 'header', 'record'))
    end

    # The required keys a draft could not fill (no table header, no furniture found), as placeholders to edit: the
    # rank and name labels of the dictionary and the rank anchor. Still valid for the schema, so the review page opens.
    def placeholder(profile)
      return profile if profile.key?('detect') && profile.dig('header', 'labels').present?

      @notes << 'no results table header recognised: the labels are placeholders to replace with the printed ones'
      profile['header'] = { 'labels' => PLACEHOLDER_LABELS } if profile.dig('header', 'labels').blank?
      profile['detect'] = { 'header_labels' => PLACEHOLDER_LABELS.keys } if profile['detect'].blank?
      profile['record'] ||= { 'anchor' => ['rank'] }
      profile
    end
  end
end
