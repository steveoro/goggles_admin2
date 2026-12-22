# frozen_string_literal: true

module SeasonBoard
  class CatchUp
    #
    # = SeasonBoard::CatchUp::State
    #
    # (0.20.53) The last catch-up pass of a year pair, in the ops snapshot 'season_board.catch_up:<year>':
    # { 'queued_at', 'finished_at', 'counts', 'queued', 'error' } (ISO times). The controller writes 'queued_at'
    # (SeasonBoard::CatchUpsController), the job the rest (SeasonBoardCatchUpJob). A pass is queued while 'queued_at'
    # is younger than QUEUED_FOR and no 'finished_at' came after it (a lost job frees the button after QUEUED_FOR).
    # Never raises: without the ops DB, nothing is queued and nothing is read.
    #
    module State
      KEY_PREFIX = 'season_board.catch_up:'
      QUEUED_FOR = 30.minutes
      SOURCE = 'SeasonBoard::CatchUp'

      module_function

      def key(year) = "#{KEY_PREFIX}#{year.to_i}"

      # The stored Hash of the pair's last pass, or nil.
      def read(year) = Ops.safely { Ops::Snapshot.read(key(year))&.payload if Ops.available? }

      # A pass of the pair was queued (+now+: its time).
      def queue!(year, now: Time.current) = write(year, (read(year) || {}).merge('queued_at' => now.iso8601(3)))

      # The pass of the pair ended: +outcome+ (String keys: 'counts', 'queued' or 'error') stored with 'finished_at'.
      def finish!(year, outcome)
        write(year, (read(year) || {}).except('counts', 'queued', 'error').merge(outcome).merge('finished_at' => Time.current.iso8601(3)))
      end

      # True while a pass of the pair is queued or running (see the module notes).
      def queued?(year, now: Time.current)
        state = read(year) || {}
        queued_at = time(state['queued_at'])
        return false unless queued_at && queued_at > now - QUEUED_FOR

        finished_at = time(state['finished_at'])
        finished_at.nil? || finished_at < queued_at
      end

      def write(year, payload) = Ops.safely { Ops::Snapshot.write!(key(year), payload, source: SOURCE) if Ops.available? }

      def time(value)
        value.present? ? Time.zone.parse(value.to_s) : nil
      rescue ArgumentError
        nil
      end
    end
  end
end
