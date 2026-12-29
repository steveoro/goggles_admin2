# frozen_string_literal: true

# Ops DB (0.41.0): when the answer of a remote write was copied to the local DB (the GoggleCup calls: the API returns
# the changed rows, SyncCupToLocal writes them and checks that the local rows equal them). Such a write is no
# remote-only write for the DB sync check (Ops::RemoteWrite.remote_only, Drift::Check); NULL for every other write.
class AddMirroredAtToRemoteWrites < ActiveRecord::Migration[8.1]
  def change
    add_column :remote_writes, :mirrored_at, :datetime
  end
end
