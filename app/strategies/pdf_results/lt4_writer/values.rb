# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Values
    #
    # Normalisers for the printed strings of a PdfResults::Records structure, shared by the LT4 writer and by
    # PdfResults::Validation. Pure functions: no DB, no I/O, never raise.
    #
    module Values
      module_function

      STROKE_LABELS = PdfManifests::Lt4Builder::STROKE_LABELS

      # Cleaned text (one space between words, typographic apostrophes and backticks as "'", no '|' since it separates
      # the parts of a swimmer key) or +nil+ when blank.
      def text(value)
        str = value.to_s.tr('`’|', "''/").gsub(/\s+/, ' ').strip
        str.empty? ? nil : str
      end

      # 'F' | 'M' | 'X' (relays only) | nil, from a printed gender ("F", "Femmine", "M", "MASCHI", "X", "Misti").
      def gender(value, relay: false)
        str = value.to_s.strip.upcase
        code = if str.match?(/\A(?:X|MIST|MIX|MX)/) then 'X'
               elsif str.start_with?('F') then 'F'
               elsif str.start_with?('M') then 'M'
               end
        code == 'X' && !relay ? nil : code
      end

      # Canonical outcome of a result ('DSQ' | 'DNS' | 'DNF' | 'NC') or +nil+: the status cell first, then a status
      # printed in the rank or in the timing band; a DSQ reason alone means 'DSQ'.
      def status(result)
        found = Tokens.status(result.status) || Tokens.status(result.rank)
        found ||= Tokens.status(result.timing) unless Tokens.timing?(result.timing)
        found || (text(result.dsq_reason) ? 'DSQ' : nil)
      end

      # The outcome marker of +result+ as printed ("NP", "Ass.", "RT"), cleaned: the reader's +status_text+, else the
      # text #status read its outcome from (the status cell, the rank or the timing band: for a section's status, its
      # canonical code); +nil+ without a status, or for a DSQ known only from its reason.
      def status_text(result)
        return unless status(result)

        timing = result.timing unless Tokens.timing?(result.timing)
        text(result.status_text) || text([result.status, result.rank, timing].find { |value| Tokens.status(value) })
      end

      # Integer from a printed small number ("3", "03"), +nil+ otherwise.
      def integer(value)
        str = value.to_s.strip
        str.match?(/\A\d{1,3}\z/) ? str.to_i : nil
      end

      # Heat number: "3" => 3, "5 SX" / "5 DX" (the two halves of a split heat: the number is the heat) => 5,
      # "unica" (single heat) => 1, +nil+ otherwise.
      def heat(value)
        str = value.to_s.strip
        return 1 if str.casecmp?('unica')

        integer(str[/\A\d{1,3}(?!\d)/])
      end

      # Lap length in metres (Integer) from an Integer or a printed label ("50", "50 m"); +nil+ when unknown.
      def lap_length(lap)
        value = lap.length
        return value if value.is_a?(Integer) && value.positive?

        Tokens.lap_label(value.to_s) || value.to_s[/\d+/]&.to_i&.nonzero?
      end

      # Laps of +result+ as [[length, Lap], ...] sorted by length (laps without a length are dropped).
      def sorted_laps(result)
        Array(result.laps).filter_map { |lap| (len = lap_length(lap)) && [len, lap] }.sort_by(&:first)
      end

      # The event of +event+ in the crawler's terms, or +nil+ when its distance or stroke is unknown:
      #   { code: '4X50SL', length: '4X50', stroke: 'SL', relay: true, phases: 4, phase_length: 50, total: 200,
      #     gender: 'F' | 'M' | 'X' (relays only) | nil, description: '4X50m Stile Libero' }
      def event_info(event)
        length, stroke = length_and_stroke(event)
        return unless length && stroke

        relay = event.relay == true || length.include?('X')
        phases, phase_length = relay ? length.split('X').map(&:to_i) : [1, length.to_i]
        return if phases.to_i.zero? || phase_length.to_i.zero?

        {
          code: "#{length}#{stroke}", length:, stroke:, relay:, phases:, phase_length:, total: phases * phase_length,
          gender: gender(event.gender, relay:), description: "#{length}m #{STROKE_LABELS.fetch(stroke, stroke)}"
        }
      end

      # Readable label of an event for messages ("100SL F", or the printed title when the code is unknown).
      def event_label(event)
        info = event_info(event)
        return text(event.title) unless info

        [info[:code], info[:gender] || gender(event.gender)].compact.join(' ')
      end

      # [length, stroke] upcased ("4X50", "SL"), from the event fields or, when missing, from its printed title.
      def length_and_stroke(event)
        length = text(event.length)
        stroke = text(event.stroke)
        unless length && stroke
          parsed = Titles.event(event.title.to_s)
          length ||= parsed&.dig(:length)
          stroke ||= parsed&.dig(:stroke)
        end
        return [nil, nil] unless length && stroke

        [length.to_s.delete(' ').upcase, stroke.to_s.upcase]
      end
    end
  end
end
