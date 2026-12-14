# frozen_string_literal: true

module Sources
  module Archive
    #
    # = Sources::Archive::Buttons
    #
    # The Archive / Move back button of each row of one Files tab page (0.20.18): built once per page, it lists each
    # folder once (Sources::Archive::Group cache) and reads each season's Sources::Archive::Journal once. A results set
    # in 'results.done' gets Move back only when the Archive button put it there.
    #
    class Buttons
      Button = Data.define(:direction, :group, :destination)

      def initialize(data_root:)
        @data_root = Pathname.new(data_root)
        @cache = {}
        @journals = {}
      end

      # The Button of the file at +relative+ (to the data root), or nil.
      def for(relative)
        direction, destination = direction_of(relative.to_s)
        return unless direction
        # (a results.done file moves back only after an Archive into it: no grouping for the others)
        return if relative.to_s.start_with?('results.done/') && !journal(relative).archived_by_button?(relative.to_s)

        group = Group.for(relative, data_root: @data_root, cache: @cache)
        return unless group
        return if direction == :move_back && group.kind == :results_set && !journal(relative).set_movable_back?(group.files, base: group.base)

        Button.new(direction:, group:, destination:)
      end

      private

      def direction_of(relative)
        if (folder = Archive.done_folder_for(relative))
          [:archive, folder]
        elsif (folder = Archive.working_folder_for(relative))
          [:move_back, folder]
        end
      end

      def journal(relative)
        season_id = Archive.season_of(relative)
        @journals[season_id] ||= Journal.new(data_root: @data_root, season_id:)
      end
    end
  end
end
