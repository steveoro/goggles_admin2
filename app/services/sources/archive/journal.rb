# frozen_string_literal: true

module Sources
  module Archive
    #
    # = Sources::Archive::Journal
    #
    # Reads the moves of the Archive / Move back runs of a season (the 'MOVES.txt' of the 'archive-*' and 'moveback-*'
    # run folders under 'results.backup/<season>', Sources::Cleanup::RunFolder) to tell a results set the Archive
    # button put in 'results.done' (it may move back) from one a commit archived (it never does: its rows are in the
    # DB). The clean-up and handover runs are not read. A set moves back only when the button put every one of its
    # files there and no commit of its base ended since (a commit archives its set over the same names:
    # Ops::CommitReport).
    #
    class Journal
      PREFIXES = %w[archive- moveback-].freeze
      LINE_RE = /\A(?<time>\S+)\t(?<status>\S+)\t(?<from>.+) -> (?<to>.+)\z/

      def initialize(data_root:, season_id:)
        @root = Pathname.new(data_root)
        @season_id = season_id
      end

      # True when the latest move naming +relative+ (source or destination) is an Archive that put it there.
      def archived_by_button?(relative) = archived_at(relative).present?

      # Time of the Archive that put +relative+ in its '.done' folder when it is the latest move naming it, else nil.
      def archived_at(relative)
        latest = latest_moves[relative]
        return unless latest && latest[:to] == relative && latest[:status] == 'moved' && latest[:prefix] == 'archive-'

        Time.iso8601(latest[:order].first)
      rescue ArgumentError
        nil
      end

      # True when the Archive button put every file of a results set (+files+, relative) in 'results.done' and no commit
      # of its +base+ ended since (false without the ops DB).
      def set_movable_back?(files, base:)
        times = files.map { |file| archived_at(file) }
        times.none?(&:nil?) && !committed_since?(base, times.min)
      end

      private

      # path => the latest move naming it (source or destination).
      def latest_moves
        @latest_moves ||= moves.each_with_object({}) do |move, index|
          [move[:from], move[:to]].each { |path| index[path] = move if index[path].nil? || (index[path][:order] <=> move[:order]) == -1 }
        end
      end

      def committed_since?(base, time)
        Ops.safely(true) do
          Ops::CommitReport.where(season_id: @season_id, source_base: base, status: Ops::CommitReport::COMMITTED_STATUSES)
                           .exists?(['COALESCE(finished_at, requested_at) >= ?', time])
        end
      end

      # Every move line of the season's archive / move-back runs: { status:, from:, to:, prefix:, order: } (read once).
      # +order+ sorts by the line's time (seconds), then by the journal's last write (two runs of the same second), then
      # by the line's place in its journal.
      def moves
        @moves ||= run_files.flat_map do |path|
          prefix = PREFIXES.find { |name| path.dirname.basename.to_s.start_with?(name) }
          written = path.mtime.to_r
          path.each_line(chomp: true).with_index.filter_map do |line, index|
            match = LINE_RE.match(line)
            match && { status: match[:status], from: match[:from], to: match[:to], prefix:, order: [match[:time], written, index] }
          end
        end
      end

      def run_files
        folder = @root.join(Cleanup::BACKUP_FOLDER, @season_id.to_s)
        return [] unless folder.directory?

        PREFIXES.flat_map { |prefix| Pathname.glob(folder.join("#{prefix}*", Cleanup::MOVES_FILE)) }.select(&:file?)
      end
    end
  end
end
