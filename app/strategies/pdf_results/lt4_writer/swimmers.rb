# frozen_string_literal: true

module PdfResults
  class Lt4Writer
    #
    # = PdfResults::Lt4Writer::Swimmers
    #
    # Swimmer keys and the root 'swimmers' dictionary of the LT4 file, in the crawler's shape:
    #
    #   "G|LAST|FIRST|YEAR|TEAM" => { 'lastName', 'firstName', 'gender', 'year', 'team', 'category' }
    #
    # G is 'M', 'F' or empty (never guessed: Data-Fix Phase 3 resolves it); YEAR is empty when not printed. Names are
    # split with Import::SwimmerNameSplitter (the same splitter the Data-Fix solvers use), so the keys survive the
    # rebuild done by Import::Solvers::SwimmerSolver unchanged. Keys without a value are left out of an entry.
    #
    # The same name + year + team printed with a gender somewhere in the document (e.g. in a gendered event) lends it
    # to its gender-less rows (#remember_gender / #gender_for): a fact of the same document, not a guess. Conflicting
    # genders lend nothing.
    #
    class Swimmers
      def initialize
        @entries = {}
        @known_genders = {}
      end

      # [last, first] of a printed "LAST FIRST" name (first is '' for a single word).
      def self.split(name)
        last, first, = Import::SwimmerNameSplitter.split_complete_name(name)
        [last.to_s, first.to_s]
      end

      # Notes the gender ('M' | 'F') printed for a swimmer identity.
      def remember_gender(name, year, team, gender)
        return unless %w[M F].include?(gender)

        (@known_genders[identity(name, year, team)] ||= Set.new) << gender
      end

      # +own+ when given, else the only gender noted for the same identity, else +nil+.
      def gender_for(name, year, team, own)
        return own if own

        known = @known_genders[identity(name, year, team)]
        known&.size == 1 ? known.first : nil
      end

      # Adds (or completes) the entry of a swimmer and returns its key.
      def add(name:, year:, team:, gender:, category: nil)
        last, first = self.class.split(name)
        key = [gender.to_s, last, first, year.to_s, team.to_s].join('|')
        entry = (@entries[key] ||= { 'lastName' => last, 'firstName' => first, 'gender' => gender, 'year' => year,
                                     'team' => team }.compact)
        entry['category'] ||= category if category
        key
      end

      # The dictionary, sorted by key.
      def to_h
        @entries.sort.to_h
      end

      private

      def identity(name, year, team)
        [*self.class.split(name), year.to_s, team.to_s].join('|').upcase
      end
    end
  end
end
