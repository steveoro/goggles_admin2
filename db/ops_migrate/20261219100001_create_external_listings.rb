# frozen_string_literal: true

# Ops DB (db/ops/<env>.sqlite3): one event of the FICR or Go&Swim lists, matched with a FIN row of the Season board
# (see Ops::ExternalListing, ExternalWatch::Run; 0.20.32). Not rebuildable: the confirmations and dismissals live here.
class CreateExternalListings < ActiveRecord::Migration[8.1]
  def change
    create_table :external_listings do |t|
      t.string :site, null: false
      t.string :external_id, null: false
      t.integer :season_id, null: false
      t.string :title, null: false
      t.date :first_date, null: false
      t.date :last_date, null: false
      t.string :town
      t.string :url, null: false
      t.string :verdict, null: false, default: 'unmatched'
      t.string :fin_event_id
      t.json :candidates
      t.string :status, null: false, default: 'new'
      t.integer :decided_by
      t.datetime :decided_at
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at, null: false
      t.timestamps

      t.index %i[site external_id], unique: true
      t.index %i[season_id fin_event_id]
      t.index %i[season_id status verdict]
    end
  end
end
