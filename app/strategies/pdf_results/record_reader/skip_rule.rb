# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::SkipRule
    #
    # Which lines are read as nothing under a skip heading (+sections.skip+: a table holding no results, FICR "Punteggio
    # Master" and "Classifica per Società", FIN "Classifica società" and "Classifica punti FINA"; Context#skipping).
    # Every line is, but:
    # - a header block, an ignored, meeting or place line (taken as usual; a header block with a timing column ends the
    #   skipping, the header of the skipped table itself does not: PageWalker);
    # - another skip heading and a team ranking title (the second ends the skipping);
    # - an event title printed without a time nor a points total (it ends the skipping). A row of such a table may name
    #   its event ("1 ROSSI Mario 1990 ITA 1500m Stile Libero ... 21:26.84"), print the points glued to the time
    #   ("AQUAMORE ACQUA13 4X50SL 1:49.71(904,20) ...") or name a team that reads like an event ("25 SA-FA 2000 SSD ...
    #   1416,31 16669,32"): with its time or its points it stays skipped.
    #
    module SkipRule
      KEPT_TYPES = %i[header ignore meeting place].freeze
      KEPT_SECTIONS = %i[skip ranking].freeze
      # Points glued to a time ("1:49.71(904,20)") and a points value or total with its decimals ("16669,32").
      GLUED_POINTS_RE = /\([\d.]+,\d{1,2}\)\z/
      POINTS_RE = /\A\d[\d.]*,\d{1,2}\z/

      module_function

      # +kind+: the PagePlan kind of +line+, or nil; the block answers the event title read on +line+ (nil when none),
      # asked only for a line of no kind.
      def skipped?(line, kind)
        return !(KEPT_TYPES.include?(kind.type) || (kind.type == :section && KEPT_SECTIONS.include?(kind.rule.kind))) if kind

        yield.nil? || line.words.any? { |word| value?(word.text) }
      end

      # A time (its glued points left out) or a points value: never printed by an event title.
      def value?(text) = POINTS_RE.match?(text) || Tokens.timing?(text.sub(GLUED_POINTS_RE, ''))
    end
  end
end
