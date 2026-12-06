# frozen_string_literal: true

module DataFix
  class CorrectionGate
    #
    # = DataFix::CorrectionGate::RelayPlan
    #
    # The commit plan of the staged relay results (see Plan). Relays have no overwrite reconciler yet, so today a
    # staged relay is either bound by id to an existing MRR (Phase 5, 'meeting_relay_result_id': updated in place, in
    # its own program) or created; no relay is moved to another program or deleted by the commit.
    #
    # The one place that must learn the relay reconciler (plan phase C3, DataFix::RelayResultOverwriteReconciler,
    # stored under '_meta.relay_result_overwrite'): #extra_targets from its reassignments (an MRR corrected in place,
    # i.e. moved to the program of the staged relay, +:via+ 'reassign' with its team change), #deleted_ids from its
    # deletions and merges, #purge_enabled? and #error from its block, like IndividualPlan. The binding by time of
    # plan phase C2 needs nothing here: it only fills 'meeting_relay_result_id'.
    #
    class RelayPlan < Plan
    end
  end
end
