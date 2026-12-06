# frozen_string_literal: true

module Import
  module Phase5Steps
    #
    # = StagingContext
    #
    # The services of an Import::Phase5Populator offered to its staging steps (RelayStager): the populator state
    # they read and the (private) populator helpers they call, listed here one by one.
    #
    # Every call is forwarded to the populator when it happens, never cached: a step always reads the current
    # state of the build (the populator replaces some of it on every #populate!), and a stub on the populator's
    # method (phase5_populator_spec.rb stubs several of them) still intercepts the call made by the step.
    #
    # The "step hooks" at the bottom are the step's own methods dispatched through the populator: the populator
    # forwards each one back to the step (Phase5Populator#create_mrr_record -> RelayStager#create_mrr_record, ...).
    # (The binding of the relays to the existing ones is RelayStager's own: Phase5Steps::RelayBinder.)
    # They exist only so that the populator specs, which stub them on the populator, keep intercepting them.
    #
    # @author Steve A.
    #
    class StagingContext
      # == Params:
      # - populator: the Import::Phase5Populator of the build
      def initialize(populator)
        @populator = populator
      end

      # -- State --------------------------------------------------------------
      delegate :source_path, :source_data, :data_integrator, :stats, to: :@populator
      # True when the last create_import_record! call created its row (false when it reused a row of this run).
      def last_record_created? = @populator.send(:last_record_created?)

      # -- Parity counters ----------------------------------------------------
      def count_expected!(...) = @populator.send(:count_expected!, ...)
      def count_staged!(...) = @populator.send(:count_staged!, ...)
      def count_unmapped_event!(...) = @populator.send(:count_unmapped_event!, ...)

      # -- Events and programs ------------------------------------------------
      def extract_distance(...) = @populator.send(:extract_distance, ...)
      def extract_stroke(...) = @populator.send(:extract_stroke, ...)
      def build_event_key(...) = @populator.send(:build_event_key, ...)
      def session_order_for_event(...) = @populator.send(:session_order_for_event, ...)
      def build_program_key(...) = @populator.send(:build_program_key, ...)
      def find_meeting_program_id(...) = @populator.send(:find_meeting_program_id, ...)
      def find_meeting_event_id(...) = @populator.send(:find_meeting_event_id_from_phase4, ...)
      def add_to_programs(...) = @populator.send(:add_to_programs, ...)

      # -- Teams, swimmers, badges --------------------------------------------
      def build_team_key_from_result(...) = @populator.send(:build_team_key_from_result, ...)
      def find_team_id(...) = @populator.send(:find_team_id, ...)
      def find_team_affiliation_id(...) = @populator.send(:find_team_affiliation_id, ...)
      def find_swimmer_data(...) = @populator.send(:find_swimmer_data, ...)
      def find_badge_id(...) = @populator.send(:find_badge_id, ...)

      # -- Result values and staging rows -------------------------------------
      def parse_timing_string(...) = @populator.send(:parse_timing_string, ...)
      def result_disqualified?(...) = @populator.send(:result_disqualified?, ...)
      def disqualification_notes(...) = @populator.send(:disqualification_notes, ...)
      def create_import_record!(...) = @populator.send(:create_import_record!, ...)
      def pool_for_ranking!(...) = @populator.send(:pool_for_ranking!, ...)
      def broadcast_progress(...) = @populator.send(:broadcast_progress, ...)

      # -- Step hooks (see the class comment) ---------------------------------
      def find_existing_mrs(...) = @populator.send(:find_existing_mrs, ...)
      def find_existing_relay_lap(...) = @populator.send(:find_existing_relay_lap, ...)
      def create_mrr_record(...) = @populator.send(:create_mrr_record, ...)
      def create_relay_swimmers(...) = @populator.send(:create_relay_swimmers, ...)
      def create_relay_laps(...) = @populator.send(:create_relay_laps, ...)
    end
  end
end
