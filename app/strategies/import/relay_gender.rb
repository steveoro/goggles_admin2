# frozen_string_literal: true

module Import
  #
  # = Import::RelayGender
  #
  # The gender of a relay result ('M', 'F' or 'X' for a mixed relay), resolved in Phase 5 (Phase5::DataIntegrator)
  # so that the commit never has to guess it. Sibling of Import::RelayCategory.
  #
  # Rules of .resolve, first match wins:
  # 1. the printed gender of the relay row (source 'printed');
  # 2. the members (source 'members'): two genders among them => 'X' (even when some members are unknown); a
  #    complete relay (+legs+ members) whose members all have the same known gender => that gender;
  # 3. the gender of the event (source 'event');
  # 4. otherwise nil (source 'unresolved'): Phase 5 does not stage the relay and its verdict is blocked.
  #
  # @author Steve A.
  #
  module RelayGender
    Resolution = Data.define(:code, :source) do
      def resolved? = code.present?
    end

    module_function

    # == Params:
    # - printed: the gender text of the relay row (nil when none);
    # - member_genders: one entry per member listed by the source ('M' / 'F', nil when unknown);
    # - event_gender: the gender text of the event (nil when none);
    # - legs: the members of a complete relay (default Import::RelayCategory::DEFAULT_LEGS).
    #
    # == Returns:
    # a Resolution.
    def resolve(printed:, member_genders:, event_gender:, legs: nil)
      code = normalize(printed)
      return Resolution.new(code:, source: 'printed') if code

      code = from_members(Array(member_genders), legs || RelayCategory::DEFAULT_LEGS)
      return Resolution.new(code:, source: 'members') if code

      code = normalize(event_gender)
      return Resolution.new(code:, source: 'event') if code

      Resolution.new(code: nil, source: 'unresolved')
    end

    # 'M', 'F' or 'X' from a gender text ("M", "Maschi", "F", "Femmine", "X", "Misti"...); nil otherwise.
    def normalize(text)
      case text.to_s.strip.upcase
      when /\AM(?!IST|IX)/ then 'M'
      when /\AF/ then 'F'
      when /\A(X|MIST|MIX)/ then 'X'
      end
    end

    def from_members(genders, legs)
      known = genders.map { |gender| normalize(gender) }
      return 'X' if known.compact.uniq.size > 1
      return known.first if known.size == legs && known.none?(&:nil?) && known.first != 'X'

      nil
    end

    private_class_method :from_members
  end
end
