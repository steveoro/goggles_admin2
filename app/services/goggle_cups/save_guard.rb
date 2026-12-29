# frozen_string_literal: true

module GoggleCups
  #
  # = GoggleCups::SaveGuard
  #
  # Tells whether a cup can be saved now (0.41.0).
  #
  # A cup save goes to the server, which creates the missing badges (and the team affiliation) of the selected
  # swimmers with its own next ids. While a script of the Outbox is not applied there, the local DB holds rows the
  # server lacks, possibly those very badges under ids the server will give to other rows: the save would then leave
  # one id on two different rows, or two badges for one swimmer. So the save waits for the push.
  #
  # Blocking scripts: the ones that changed the local DB and are not applied on the server yet (states pending, held,
  # pushing, in doubt, sent, failed). A script that was not applied to the local DB (held 'not applied locally')
  # changed nothing and does not count; one deleted on the server stays out too (nothing the operator can push).
  # Without the ops DB nothing is known about the Outbox: the save is allowed, as before.
  #
  # Only the save is guarded: compute, publish and the other cup calls create no badge.
  #
  class SaveGuard
    BLOCKING_STATES = %w[pending held pushing in_doubt sent failed].freeze
    # Scripts named in the messages.
    LISTED = 5

    # - count: the blocking scripts; scripts: the first LISTED of them in push order, as [filename, state].
    Result = Data.define(:count, :scripts) do
      def blocked? = count.positive?

      # "<filename> (<state label>)" of the listed scripts.
      def items
        scripts.map { |filename, state| "#{filename} (#{I18n.t("outbox.states.#{state}", default: state.to_s.humanize)})" }
      end

      # The blocking scripts not listed.
      def more = count - scripts.size
    end

    ALLOWED = Result.new(count: 0, scripts: []).freeze

    def self.call = new.call

    def call
      Ops.safely(ALLOWED) do
        next ALLOWED unless Ops.available?

        blocking = Ops::SqlScript.in_state(BLOCKING_STATES).where(applied_locally: [true, nil])
        Result.new(count: blocking.count, scripts: blocking.ordered.limit(LISTED).pluck(:filename, :state))
      end
    end
  end
end
