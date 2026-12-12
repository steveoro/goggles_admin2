# frozen_string_literal: true

module PdfResults
  class Validation
    #
    # = PdfResults::Validation::DuplicateSwims
    #
    # 'duplicate_swim' (error): in one individual event, a result with the same final time as an earlier one whose
    # swimmer name is the same (case and spacing ignored) or that name cut short (FICR cuts names at about 20
    # characters: "MONDINELLI ALESSAND"). EventBook already keeps a swim printed twice once and merges the listings of
    # a swim whose printed laps agree, so what is left is one swim read twice from two tables: a page the profile does
    # not know read with the bands of the page before (the FICR "Punteggio Master" table of the Campionato Indoor, Noci,
    # before 0.20.13). Relays are left out: two relays of one team may share a time (17° Trofeo Città di Saronno).
    # Results without a time or a name are left out. The flag goes to the later result.
    #
    class DuplicateSwims
      # A name shorter than this is never matched as a prefix (only as an equal name).
      MIN_PREFIX = 8

      def initialize(document)
        @document = document
      end

      def call
        Array(@document.events).reject(&:relay).each { |event| check(Array(event.results)) }
      end

      private

      def check(results)
        seen = {}
        results.each do |result|
          time = Tokens.timing_hundredths(result.timing.to_s)
          name = normalize(result.name)
          next if time.nil? || name.empty?

          earlier = Array(seen[time]).find { |other| same_name?(name, normalize(other.name)) }
          earlier ? flag(result, earlier) : (seen[time] ||= []) << result
        end
      end

      def same_name?(name, other)
        return true if name == other

        shorter, longer = [name, other].sort_by(&:size)
        shorter.size >= MIN_PREFIX && longer.start_with?(shorter)
      end

      def flag(result, earlier)
        message = "#{result.name} (#{result.timing}) is read twice: also #{earlier.name} on page #{earlier.page}"
        Validation.flag!(result, 'duplicate_swim', message, page: result.page, severity: :error)
      end

      def normalize(text)
        text.to_s.squish.upcase
      end
    end
  end
end
