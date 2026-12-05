# frozen_string_literal: true

module PdfResults
  class ProfileDraft
    #
    # = PdfResults::ProfileDraft::Dictionary
    #
    # The global vocabulary of the deterministic draft (no LLM): the header label synonyms printed by the result
    # software families seen so far, and the words telling page furniture, heat and unranked headings apart.
    #
    # Labels are compared like Geometry::LabelMatcher compares them (case-insensitive, blanks and typographic
    # apostrophes ignored), and written into the draft with the spelling printed in the PDF. A field that the profile
    # schema does not list (Profile::Schema::FIELDS) is never proposed.
    #
    module Dictionary
      # Field and alignment of each known label (normalised spelling => [field, align, relay marker]). A relay marker
      # tells a relay table: the relay name column, or the column of the relay swimmers (Niagara's 'Frazionista').
      LABELS = {
        'pos' => [:rank], 'pos.' => [:rank], 'cl.' => [:rank], 'cl' => [:rank], 'class.' => [:rank], 'clas.' => [:rank],
        'piazz.' => [:rank], 'rank' => [:rank], 'classifica' => [:rank], 'ord' => [:rank], 'ord.' => [:rank],
        'cr' => [:lane], 'crs' => [:lane], 'cor.' => [:lane], 'corsia' => [:lane], 'lane' => [:lane],
        'batt' => [:heat], 'batt.' => [:heat], 'batteria' => [:heat],
        'cognomeenome' => [:name, :left], 'cognomenome' => [:name, :left], 'nominativo' => [:name, :left], 'atleta' => [:name, :left],
        'nome' => [:name, :left], 'concorrente' => [:name, :left], 'name' => [:name, :left],
        'staffetta' => [:relay_name, :left, true], 'frazionista' => [:name, :left, true],
        'anno' => [:year], 'nato' => [:year], 'a.n.' => [:year], 'year' => [:year],
        'naz' => [:nation_or_category], 'naz.' => [:nation_or_category], 'nazione' => [:nation],
        'cat' => [:category], 'cat.' => [:category], 'categ.' => [:category], 'categoria' => [:category],
        "societa'" => [:team, :left], 'società' => [:team, :left], 'societa' => [:team, :left], 'soc.' => [:team, :left],
        'team' => [:team, :left], 'squadra' => [:team, :left], 'club' => [:team, :left],
        'arrivo' => [:timing, :right], 'finale' => [:timing, :right], 'tempo' => [:timing, :right], 'time' => [:timing, :right],
        'punti' => [:score], 'p.tab' => [:score], 'fina' => [:score], 'pt' => [:score], 'pt.' => [:score], 'pti' => [:score], 'punteggio' => [:score],
        'codice' => [:badge_code], 'cod.' => [:badge_code], 'tessera' => [:badge_code], 'matricola' => [:badge_code],
        'reg.' => [:region], 'reg' => [:region], 'regione' => [:region],
        'record' => [:ignore]
      }.freeze

      # Longest label, in words ('COGNOME E NOME').
      MAX_LABEL_WORDS = 4

      # The repeated occurrence of a label printed twice on one header line ('POS ... BATT CRS POS'): the field it gets.
      REPEATED = { rank: :heat_rank }.freeze

      # Lines naming the page or the document kind ('Risultati', 'Riepilogo'): page text and ignored lines.
      PAGE_WORDS = /\A(?:risultati|riepilogo|classifiche?|results|batterie|finali|risultati - gara)(?: completi)?\z/i

      # Lines naming the software or the timing service that printed the PDF (a footer or a header credit).
      CREDIT_WORDS = /\b(?:software|elaborazione|elaborato|generato|cronometraggio|cronometristi|www\.|https?:|by)\b|[®©]/i

      # Lines printed with a page number ('Page 2', 'Pagina 2 di 5', 'Foglio n. 9'): the best footer signatures.
      PAGE_NUMBER_WORDS = /\b(?:page|pagina|pag\.|foglio)\b/i

      # A legend line: a short code, then ' = ' and its meaning ('nc = Non Classificato').
      LEGEND = /\A\S{1,4} = \S/

      # A line printing only a page number.
      PAGE_NUMBER_ONLY = /\A(?:page|pagina|pag\.|foglio)(?: n\.)? ?\d+(?: (?:di|of) \d+)?\z/i

      # Repeated lines that are never data: publication stamps, legends, the timing method.
      NOISE_WORDS = /\A(?:pubblicat|stampat|elaborazion|cron:|legenda|tempo manuale|risultati disponibili|generato|software)/i

      # The pool length as printed in a title or a footer ('V. 50m', 'vasca da 25', '8 corsie 25m'), as Titles reads it.
      POOL_SOURCES = [
        '\\bV\\. ?(?<pool>25|50) ?m', '\\b[Vv]asca:? (?:da |di )?(?<pool>25|50)\\b', '\\bcorsie (?<pool>25|50) ?m\\b',
        '\\b(?<pool>25|50) ?m (?:pool|vasca)\\b'
      ].freeze

      # Heat headings ('Serie 1 di 10', 'Serie unica', 'Batteria 3').
      HEAT_WORDS = %w[serie batteria heat].freeze

      # Team ranking titles ("CLASSIFICA SOCIETA' Punteggio Tabellare").
      RANKING_TITLE = /\Aclassifica (?:societ|squadre|a squadre|per societ)/i

      # Unranked section headings ('NON CLASSIFICATI', 'Non Classificati', 'Squalificati').
      UNRANKED = /\A(?:non classificat[ie]|squalificat[ie]|fuori classifica|non partiti|ritirati)\z/i

      module_function

      # [field, align, relay marker] of the printed +label+ (one or more words), or nil.
      def label(text)
        found = LABELS[Geometry::LabelMatcher.normalize(text)]
        found && Profile::Schema::FIELDS.include?(found.first.to_s) ? found : nil
      end
    end
  end
end
