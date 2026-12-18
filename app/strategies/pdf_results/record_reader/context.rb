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
    # - <tt>unranked</tt>: the canonical status of the current unranked section ("NC" for "NON CLASSIFICATI"), or nil;
    # - <tt>skipping</tt>: true under the heading of a table holding no results (+sections.skip+), until the next
    #   header block of a results table (one with a timing column), event title or team ranking title (PageWalker).
    #
    # A new event clears the category, the heat and the unranked state; a category or heat section clears the unranked
    # state, and so does a row printing a rank and a lane (PageWalker, #end_unranked!); the title of a team ranking table
    # clears everything (its rows belong to no event). A skip heading leaves the event, category and heat as they are.
    #
    Context = Struct.new(:event, :category, :heat, :unranked, :skipping, keyword_init: true) do
      def enter_event(event)
        self.event = event
        self.category = self.heat = self.unranked = nil
        self.skipping = false
      end

      def enter(kind, value)
        case kind
        when :skip then return self.skipping = true
        when :category then self.category = value
        when :heat then self.heat = value
        when :unranked then return self.unranked = value
        when :ranking then return enter_event(nil)
        end
        end_unranked!
      end

      # Ends the unranked section, keeping the event, the category and the heat.
      def end_unranked! = self.unranked = nil
    end
  end
end
