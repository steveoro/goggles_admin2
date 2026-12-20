# frozen_string_literal: true

module ExternalWatch
  #
  # = ExternalWatch::Names
  #
  # The name signals of a meeting title, shared by the sites (ExternalWatch::Matcher):
  # - #words: the distinctive words (lower case, no accents, at least 3 letters, no digits), without the words every
  #   title shares (STOP: 'trofeo', 'master', 'città', ...) nor the SEASONAL ones;
  # - #seasonal_words: the seasonal words ('natale', 'christmas', ...): many meetings of a month share them, so they
  #   count only next to another signal (the town or the edition);
  # - #edition: the edition number ('25°', '1^', '1ª', a leading '7 ', a Roman 'XXI' / 'XVIII°' / 'II^' / 'IIIª'), nil
  #   without one;
  # - #not_masters?: a title naming a youth, lifesaving or para meeting (NOT_MASTERS) and not 'master' (0.20.32 review:
  #   such a meeting is never sure, however well it fits the dates, the town and a word).
  #
  module Names
    STOP = %w[
      trofeo trofei master masters meeting citta nuoto campionato campionati open regionale regionali memorial coppa fin
      edizione ediz prova tappa manifestazione swim swimming gara gare nazionale internazionale circuito circuit cup
      trophy club sport asd ssd della delle dello degli del dei di da the and con per sotto
    ].freeze
    # (0.20.40) with their inflected forms; never 'pasquale' (a first name: 'Memorial Pasquale ...').
    SEASONAL = %w[natale natalizio natalizia natalizi natalizie christmas xmas winter inverno invernale invernali estate estivo
                  estiva estivi estive summer primavera primaverile primaverili autunno autunnale autunnali befana capodanno pasqua
                  carnevale].freeze
    NOT_MASTERS = %w[
      esordienti ragazzi categoria cadetti junior juniores assoluti assoluto squadre salvamento lifesaving fisdir finp propaganda
      giovanili disabili paralimpico paralimpici
    ].freeze
    MASTERS = %w[master masters].freeze
    ORDINAL = /(\d{1,3})\s*[°ºª^]/
    LEADING_NUMBER = /\A\s*(\d{1,3})\s+\p{Alpha}/
    ROMAN = /\A\s*([IVXLC]+)(?:[°ºª^]|\s)|\b([IVXLC]+)[°ºª^]/
    VALID_ROMAN = /\A(?=[IVXLC])C{0,3}(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3})\z/
    ROMAN_VALUES = { 'I' => 1, 'V' => 5, 'X' => 10, 'L' => 50, 'C' => 100 }.freeze

    module_function

    def tokens(text)
      ActiveSupport::Inflector.transliterate(text.to_s).downcase.gsub(/[^a-z0-9]+/, ' ').split
                              .select { |token| token.length >= 3 && !token.match?(/\d/) }.uniq
    end

    def words(text) = tokens(text) - STOP - SEASONAL

    def seasonal_words(text) = tokens(text) & SEASONAL

    # The words of a town or place ('Verolanuova (BS)' => ['verolanuova'], "L'Aquila" => ['aquila']).
    def town_words(text) = tokens(text) - STOP

    def not_masters?(title)
      words = tokens(title)
      words.intersect?(NOT_MASTERS) && !words.intersect?(MASTERS)
    end

    def edition(title)
      text = title.to_s
      number = text[ORDINAL, 1] || text[LEADING_NUMBER, 1]
      return number.to_i if number

      match = text.match(ROMAN)
      roman = match && (match[1] || match[2])
      roman_value(roman) if roman&.match?(VALID_ROMAN)
    end

    def roman_value(roman)
      values = roman.chars.map { |char| ROMAN_VALUES.fetch(char) }
      values.each_with_index.sum { |value, index| values[index + 1].to_i > value ? -value : value }
    end
  end
end
