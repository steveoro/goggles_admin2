# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::Assembler
    #
    # Turns the field values of a record (FieldSheet) and its context into a Records::Result (used by RecordBuilder).
    #
    # - Status (canonical, Tokens.status): a status token where the time (or the rank) should be, else the status the
    #   heading of an unranked section stands for ("NON CLASSIFICATI" => NC); a not-classified result with a DSQ reason
    #   is disqualified (DBMEETING 'nc' + "Falsa partenza"). A rank that is not a rank ('-', 'fc', "0)") is nil.
    #   +status_text+ keeps the token as printed ("NP", "Ass.", "RT"; nil for a section's status): the LT4 writer
    #   writes it, Data-Fix keeps it as the note of a no-show (Import::ResultOutcome).
    # - NAZ (+nation_or_category+): a 3-letter code is the nation; anything else the category as printed ("20M"), whose
    #   letter gives the gender (individual results; a relay prints an age sum there).
    # - Category: the row's, else the section's (+defaults.category: from_row_or_section+). Gender
    #   (+defaults.gender: from_event_or_category+): the row category's letter, else the section's, else the event's
    #   (individual events: only F or M, a mixed event says nothing of its swimmers).
    # - Relay name: the relay-name column (FIN 'STAFFETTA'), else, in a header without one, the name printed on the
    #   relay row (FICR prints the relay, cut short, under 'Nominativo').
    # - Flags: the lap flags, :spill (values moved to another column), :out_of_race (an out-of-race marker such as the
    #   "FC" FIN prints on a relay row, or DBMEETING's 'fc' or "0)" in the rank column: the result stands, the
    #   federation does not rank it), :unused_words (a name on a relay row with a relay-name value is one), :no_timing,
    #   :name_or_team (FieldSheet#unsettled, individual results only: its message is the text of the line in doubt, see
    #   NameOrTeam).
    #
    class Assembler
      NATION_RE = FieldTypes::NATION_RE

      # A Records::RelaySwimmer from the field texts of a swimmer row.
      def self.swimmer(fields)
        naz = fields[:nation_or_category] || fields[:category]
        nation, category = naz&.match?(NATION_RE) ? [naz, nil] : [nil, naz]
        gender = category && Tokens.category_and_gender(category)&.last
        Records::RelaySwimmer.new(name: fields[:name].presence, year: fields[:year], gender:, category:, nation: fields[:nation] || nation)
      end

      # +relay+: :yes or :no.
      def initialize(sheet:, context:, profile:, relay:)
        @sheet = sheet
        @context = context
        @profile = profile
        @relay = relay == :yes
      end

      # The solved laps of a record that did not start: none, nor their flags.
      NoLaps = Data.define(:laps, :flags)

      # (0.20.54) The record's own rank or heat-position cell (+sheet+, among the +profile+'s 'status_in' fields) says
      # it did not start ("NP", "Ass."): RecordBuilder reads it before the lap columns can give the record a time.
      def self.marked_no_show?(sheet, profile) = %i[rank heat_rank].any? { |field| profile.status_fields.include?(field) && Tokens.status(sheet[field]) == 'DNS' }

      # (0.20.54) A record that did not start (status 'DNS') keeps no time and no laps: the lap times FICR prints on an
      # "NP" row belong to another lane of its heat.
      def result(page:, laps:, swimmers:, words:, spills:)
        laps = NoLaps.new(laps: [], flags: []) if status == 'DNS'
        Records::Result.new(
          page:, rank:, status:, status_text:, dsq_reason: @sheet[:dsq_reason], name: (@sheet[:name] unless @relay), relay_name:,
          year: @sheet[:year], gender:, nation:, category:, team: @sheet[:team], timing:, score: @sheet[:score],
          lane: @sheet[:lane], heat: @sheet[:heat] || @context.heat, heat_rank:, badge_code: @sheet[:badge_code],
          laps: laps.laps, swimmers: @relay ? swimmers : [], words:, flags: flags(laps.flags, spills, page)
        )
      end

      private

      def relay_name = @sheet[:relay_name] || (@sheet[:name] if @relay)

      def status_of(field) = @profile.status_fields.include?(field) ? Tokens.status(@sheet[field]) : nil

      def status
        found = status_of(:timing) || status_of(:rank) || heat_rank_status || @context.unranked
        found == 'NC' && @sheet[:dsq_reason] ? 'DSQ' : found
      end

      # The status printed in the heat-position cell (FICR's second layout prints "NP" / "SQ" there again), taken when
      # no time is printed: the record's status when neither the time nor the rank cell prints one. (0.20.45) Only for a
      # profile whose 'status_in' has heat_rank (ficr). A row's own token comes before its section's status (as the
      # time and rank cells do): an "NP" under "Non classificati" is a no-show.
      def heat_rank_status = (status_of(:heat_rank) if @sheet[:timing].nil?)

      # The printed token #status was read from (the timing, the rank or the heat-position cell), nil for a section's
      # status.
      def status_text
        field = %i[timing rank].find { |name| status_of(name) } || (:heat_rank if heat_rank_status)
        @sheet[field] if field
      end

      def rank
        text = @sheet[:rank]
        text if text && Tokens.rank(text)
      end

      # The heat position, nil for the status FICR's second layout prints again under "Pos" ("NP", "SQ").
      def heat_rank
        text = @sheet[:heat_rank]
        text if text && Tokens.rank(text)
      end

      # The final time (nil for a status token, or for a record that did not start: 0.20.54).
      def timing
        text = @sheet[:timing]
        text unless text.nil? || Tokens.status(text) || status == 'DNS'
      end

      def naz = @sheet[:nation_or_category]

      def nation = @sheet[:nation] || (naz if naz&.match?(NATION_RE))

      def row_category
        value = @sheet[:category] || naz
        value unless value.nil? || value.match?(NATION_RE)
      end

      def category
        return row_category if @profile.default_category == :from_row
        return if @profile.default_category == :none

        row_category || @context.category
      end

      def gender
        return if @profile.default_gender == :none
        return event_gender if @relay

        from_category = [row_category, @context.category].compact.lazy.filter_map { |code| Tokens.category_and_gender(code)&.last }.first
        from_category || (event_gender if @profile.default_gender == :from_event_or_category && %w[F M].include?(event_gender))
      end

      def event_gender = @context.event&.gender

      def flags(lap_flags, spills, page)
        notes = {
          spill: spills.any? && "moved: #{spills.join('; ')}", out_of_race: words_note('out of race', @sheet.markers + rank_marker),
          unused_words: words_note('unused', unused_words), no_timing: timing.nil? && status.nil? && 'record without a timing or a status',
          name_or_team: !@relay && @sheet.unsettled
        }
        lap_flags + notes.filter_map { |code, message| Records::Flag.new(code:, message:, page:, severity: :warn) if message }
      end

      # The rank cell when it holds an out-of-race marker (DBMEETING 'fc'; 0.20.51: the "0)" of a guest relay), else
      # nothing.
      def rank_marker
        text = @sheet[:rank]
        Tokens.out_of_race?(text) || Tokens.zero_rank?(text) ? @sheet.values[:rank] : []
      end

      # The words no field takes (a name on a relay row with a relay-name value included).
      def unused_words
        (@sheet.unused + ((@relay && @sheet.key?(:relay_name) && @sheet.values[:name]) || [])).reject { |word| @profile.dropped_word?(word.text) }
      end

      def words_note(label, words) = words.any? && "#{label}: #{words.map(&:text).join(' ')}"
    end
  end
end
