# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::CreateMatch
    #
    # Pairs the staged rows the commit creates (Plan#created) with the rows the report finds only in the PDF, one to
    # one, in order: the same event code and the same time (both without one included), then
    # - an individual result: the swimmer of the staged key ("G|LAST|First|YEAR|Team") against the printed name
    #   (PdfResults::DbComparison::Names.match: exact or a prefix either way) and the year of birth when both have one;
    # - a relay: the staged team key against the printed team or relay name (Names.team_match?).
    #
    # #matched: [[staged row, report row], ...]; #extra_creates: created rows matching no PDF-only row; #missing:
    # PDF-only rows no created row matches.
    #
    class CreateMatch
      attr_reader :matched, :extra_creates, :missing

      # +created+: Plan#created; +only_pdf+: the report rows only in the PDF of the same kind; +relay+: true for relays.
      def initialize(created, only_pdf, relay:)
        @relay = relay
        @matched = []
        @extra_creates = []
        @missing = only_pdf.dup
        created.each { |row| assign(row) }
      end

      # The parts of a swimmer key: { name: "LAST First", year: } (gender prefix and team dropped).
      def self.swimmer_of(key)
        parts = key.to_s.split('|', -1)
        parts.shift if parts.first.to_s.match?(/\A[MF]?\z/i)
        { name: "#{parts[0]} #{parts[1]}".squish, year: parts[2].to_s[/\A\d{4}\z/]&.to_i }
      end

      private

      def assign(row)
        index = @missing.index { |pdf| same?(row, pdf) }
        if index
          @matched << [row, @missing.delete_at(index)]
        else
          @extra_creates << row
        end
      end

      def same?(row, pdf)
        return false unless row[:event] == pdf[:event] && Problem.time(row[:time]) == pdf[:time]
        return team?(row, pdf) if @relay

        swimmer = self.class.swimmer_of(row[:swimmer_key])
        return false if swimmer[:year] && pdf[:year] && swimmer[:year] != pdf[:year].to_i

        !PdfResults::DbComparison::Names.match(pdf[:name], [swimmer[:name]]).nil?
      end

      def team?(row, pdf)
        PdfResults::DbComparison::Names.team_match?(row[:team_key], [pdf[:team], pdf[:relay_name]].compact)
      end
    end
  end
end
