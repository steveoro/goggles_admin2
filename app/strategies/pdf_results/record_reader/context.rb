# frozen_string_literal: true

module PdfResults
  class RecordReader
    #
    # = PdfResults::RecordReader::Context
    #
    # Where the section walk stands; carried over lines and pages:
    #
    # - <tt>event</tt>: the current Records::Event (nil before the first title);
    # - <tt>category</tt>: the code of the current category section ("20F"), <tt>heat</tt>: of the heat section ("1");
    # - <tt>unranked</tt>: the canonical status of the current unranked section ("NC" for "NON CLASSIFICATI"), or nil.
    #
    # A new event clears the category, the heat and the unranked state; a category or heat section clears the unranked
    # state; the title of a team ranking table clears everything (its rows belong to no event).
    #
    Context = Struct.new(:event, :category, :heat, :unranked, keyword_init: true) do
      def enter_event(event)
        self.event = event
        self.category = self.heat = self.unranked = nil
      end

      def enter(kind, value)
        case kind
        when :category then self.category = value
        when :heat then self.heat = value
        when :unranked then return self.unranked = value
        when :ranking then return enter_event(nil)
        end
        self.unranked = nil
      end
    end
  end
end
