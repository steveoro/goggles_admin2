# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::Assembler
    #
    # Turns the field values of a record (FieldSheet) and its context into a Records::Result (used by RecordBuilder).
    #
    # - Status (canonical, Tokens.status): a status token where the time (or the rank) should be, else the status the
    #   heading of an unranked section stands for ("NON CLASSIFICATI" => NC). A rank that is not a rank ('-') is nil.
    # - NAZ (+nation_or_category+): a 3-letter code is the nation; anything else the category as printed ("20M"), whose
    #   letter gives the gender (individual results; a relay prints an age sum there).
    # - Category: the row's, else the section's (+defaults.category: from_row_or_section+). Gender
    #   (+defaults.gender: from_event_or_category+): the row category's letter, else the section's, else the event's
    #   (individual events: only F or M, a mixed event says nothing of its swimmers).
    # - Flags: the lap flags, :spill (values moved to another column), :unused_words (a name on a relay row, such as
    #   the "FC" marker, is one), :no_timing.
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

      def result(page:, laps:, swimmers:, words:, spills:)
        Records::Result.new(
          page:, rank:, status:, dsq_reason: @sheet[:dsq_reason], name: (@sheet[:name] unless @relay), relay_name: @sheet[:relay_name],
          year: @sheet[:year], gender:, nation:, category:, team: @sheet[:team], timing:, score: @sheet[:score],
          lane: @sheet[:lane], heat: @sheet[:heat] || @context.heat, heat_rank: @sheet[:heat_rank], badge_code: @sheet[:badge_code],
          laps: laps.laps, swimmers: @relay ? swimmers : [], words:, flags: flags(laps.flags, spills, page)
        )
      end

      private

      def status_of(field) = @profile.status_fields.include?(field) ? Tokens.status(@sheet[field]) : nil

      def status = status_of(:timing) || status_of(:rank) || @context.unranked

      def rank
        text = @sheet[:rank]
        text if text && Tokens.rank(text)
      end

      def timing
        text = @sheet[:timing]
        text unless text.nil? || Tokens.status(text)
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
        result = lap_flags.dup
        result << flag(:spill, "moved: #{spills.join('; ')}", page) if spills.any?
        unused = @sheet.unused + ((@relay && @sheet.values[:name]) || [])
        result << flag(:unused_words, "unused: #{unused.map(&:text).join(' ')}", page) if unused.any?
        result << flag(:no_timing, 'record without a timing or a status', page) if timing.nil? && status.nil?
        result
      end

      def flag(code, message, page) = Records::Flag.new(code:, message:, page:, severity: :warn)
    end
  end
end
