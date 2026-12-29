# frozen_string_literal: true

# Ops DB (0.41.0): when a remote write that had been copied to the local DB (mirrored_at) lost that copy, because the
# local DB was replaced by a dump older than the write (DbRestore::PostSteps, Ops::RemoteWrite.void_mirrors_after!).
# From that time the write counts as remote-only again, whatever green check or acknowledgement came before the loss
# (Ops::RemoteWrite.remote_only_since).
class AddMirrorLostAtToRemoteWrites < ActiveRecord::Migration[8.1]
  def change
    add_column :remote_writes, :mirror_lost_at, :datetime
  end
end
