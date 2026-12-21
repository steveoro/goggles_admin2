# frozen_string_literal: true

# The engine's season factory picks any season type (ids 1..8). Since 0.20.43 the FINA and LEN types (MASLEN 7,
# MASFINA 8) change how ranks are handled (Recompute::International: printed ranks kept, typed re-rank), so a plain
# factory season is never one of them: a spec that needs one says so (season_type: / season_type_id:).
FactoryBot.modify do
  factory :season do
    season_type_id { (1..6).to_a.sample }
  end
end
