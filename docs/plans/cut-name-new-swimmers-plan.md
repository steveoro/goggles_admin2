# Cut-name new swimmers: one swimmer, not two (0.20.35)

Status: approved by the operator 2026-12-20 ("yes, build the cut-name fix as 0.20.35 after E3"); built in 0.20.35.
Ruling: step 5 (Phase 5 `twice_in_a_program` through aliases) not built: a swimmer printed whole and cut in the SAME
program is merged by the PDF reader (`EventBook#whole_name`), and the commit rehearsal's duplicate_results check
stays; cost if wrong: two results of one swimmer in one program reach the commit summary instead of Phase 5.
Ruling: no final complete_name+year guard in the committer: every equal-name pair is a Phase 3 block now.

Final review (fresh opus reviewer, 2026-12-20, "with fixes"; fixes in a second 0.20.35 commit):
- Fixed (Important): a DB swimmer was renamed when a new key with a longer name took its id; now only a row the commit
  inserted is completed, and a new key is never folded onto a bound key by the cut alone (a twin pair to answer).
- Fixed (Important): "Two swimmers" on one card could be overruled by "One swimmer" on the other; the answers are now
  stored on both cards, the latest wins, and `alias_of` always names the end of a chain (no loop).
- Fixed (re-graded Important, false merges): the cut rule now needs no other gender and a team on both keys; a card
  folded by the cut alone offers "Two swimmers"; a saved card waiting for an answer stays in the review filter;
  `VERDICT_VERSION` 7 (verdicts cached before 0.20.35 did not show the new block).
- Ruling: twins of one team and year whose names are one a prefix of the other, both long (16+ characters), are still
  folded automatically; no check that the two keys swam the same program. Cost if wrong: two real swimmers merged,
  visible as the blue pill on the card, which now offers "Two swimmers".
- Ruling: two keys bound by the solver to one DB swimmer, whole and cut, are not a shared-id question (unchanged).
  Cost if wrong: a twin bound by a loose match keeps the other's id without the review.
- Minor (deferred): keys printed with two years, given the same name and year on the cards, do not block (the commit
  rolls back on `name_and_year`); `better_new_twin` scans every entry for each new swimmer (Step 3 slower on very
  large meetings).

## The case

Christmas Swim (season 262, `2026-12-13-4°_Trofeo_Christmas_Swim-res-lt4.json`): one NEW swimmer printed with the
full name in one event (50FA) and with the name cut by the column width in another (100SL): keys
`M|GRANDOLFI|FRANCESCO GIUSEPPE|2004|ICOS SPORTING CLUB` and `M|GRANDOLFI|FRANCESCO GIUS|2004|ICOS SPORTING CLUB`.

Today (read-only check, 2026-12-20):
- `DataFix::SharedSwimmerIds#identity` / `#same_swimmer?` (`app/services/data_fix/shared_swimmer_ids.rb`) compare the
  KEY names, first name equal: the pair is not the same swimmer (used by `Verdicts::Phase3`, the Step 3 page
  `swimmers_controller.rb` ~70, the committer `Committers::Swimmer#same_swimmer_key`).
- The card edit (`update_phase3_swimmer`, swimmers_controller ~150-170) rewrites first_name/complete_name only; the key
  stays, so badges and staged MIRs keep the cut key (Phase 5 `find_swimmer_data`, phase5_populator ~601-613).
- Phase 6 (`committers/main.rb` commit_order ~423, `committers/swimmer.rb` ~106-149): two inserts. Without the edit: a
  silent duplicate swimmer + badge. With the edit: the `name_and_year` unique key (complete_name, year_of_birth) refuses
  the 2nd insert and the commit rolls back.
- PDF side: the cut rule (`PdfResults::Tokens.same_or_cut_name?`, `MeetingRoster.shortened?`, `CUT_LENGTH` 15) merges
  names only within one swim (`EventBook#whole_name`) or against an existing DB swimmer; `Lt4Writer::Swimmers#add`
  keys each printed name as is.
- Deleting the cut card leaves its badge + MIR: preflight "missing required FK(s): swimmer_id".
- Side effect: 7 cut-name pairs bound to existing swimmers show as false `shared_swimmer_ids` review groups.

## The fix

1. Rule (automatic): `SharedSwimmerIds#same_swimmer?` also true when last name, year (> 0), gender (when both have
   one) and team are equal and one "LAST FIRST" is a width cut of the other (`MeetingRoster.shortened?`, shorter one at
   least `MeetingRoster::CUT_LENGTH` chars). The target of a group is the entry with the LONGEST name.
2. Detection: `SharedSwimmerIds.new_swimmer_twins(swimmers, team_ids:)`: pairs of id-less entries with the same
   gender/year/team/last name whose first names are equal or one a prefix of the other, on the key names AND the stored
   (edited) names; kinds `:width_cut` (folded by rule 1), `:short_prefix`, `:equal_names` (equal after an edit).
   `Verdicts::Phase3` blocks on every pair not folded (`:new_swimmer_twins`). Step 3: sticky `alert-danger` + bold
   `text-bg-danger` badge naming the other key (data-integrity warnings must scream); i18n en/it.
3. Operator fold: persisted `alias_of: <target key>` on the Phase 3 entry, chosen on the card among its twins
   (`update_phase3_swimmer`, marks the operator edit, clearable); `annotate_same_swimmers!` honours it; or "different
   swimmers" (persisted `not_twin_of`) to clear a short-prefix block. An equal-names pair cannot be "different".
4. Commit: aliased/cut entries after their target (full name inserted first); `Committers::Swimmer` reuses the target
   id; final guard: a new swimmer whose complete_name + year equal one inserted in this run with the same team reuses
   it, otherwise a clear error instead of the MySQL duplicate. Badges already reuse by season+swimmer+team
   (`Committers::Badge`), MIRs resolve by key.
5. Phase 5 `twice_in_a_program` maps an alias to its target key.

Specs (FFaker names): shared_swimmer_ids_spec (width cut true, short prefix false, year/team mismatch false, longest
target, alias_of, twins kinds), committers/swimmer_same_as_spec (one insert with the full name, equal-after-edit no
raise, full first when the cut sorts first), verdicts/phase3_spec, verdicts/phase5_spec, requests phase3 (badge, alert,
alias save). Not in scope: folding across events in `Lt4Writer::Swimmers` (writer version bump; crawled files need the
Data-Fix fix anyway).

## Implementation notes (read 2026-12-20)

- `SharedSwimmerIds#same_swimmer?` compares `identity[0, 2]` (LAST, FIRST normalized); add the width-cut branch
  there (`Import::Solvers::MeetingRoster.shortened?(cut "LAST FIRST", full "LAST FIRST")`, the shorter at least
  `MeetingRoster::CUT_LENGTH`), with the year REQUIRED equal on both sides for the cut branch (stricter than the
  equal-name branch, where a missing year matches).
- `same_swimmer_of` (target of `annotate_same_swimmers!`): a bound entry first, else today "an earlier new one";
  make it the longest-named new one (ties: earlier).
- `Committers::Swimmer#same_swimmer_key` (~142) reuses the id of an already committed key that `same_swimmer?`
  says is the same; `keep_full_names` (~165) already keeps an EXISTING row's full names when the incoming is cut.
  So the commit order must put the full name first (`committers/main.rb` commit_order ~423), or, simpler and
  order-proof: when the reused row's name is the cut of the incoming one, update the row to the full names.
- Specs written 2026-12-20 (not yet run RED, the E3 suite was running): `shared_swimmer_ids_spec.rb` describe
  'a name cut by the column width' (5 examples), `swimmer_same_as_spec.rb` describe 'a new swimmer printed whole and
  cut by the column width' (3 examples). Decision taken: order-proof commit = `reuse_same_swimmer!` gets the incoming
  attributes and, when the reused row's "LAST FIRST" is `MeetingRoster.shortened?` of the incoming complete name,
  updates the row's last/first/complete name (`SqlMaker.new(row:).log_update(changes)` into sql_log, as the
  existing-row path at swimmer.rb ~90-96). `same_swimmer_of`: bound first, else the longest-named new twin (ties:
  the earlier one), so the Step 3 card points the cut at the whole one.
- Still to write: the Phase 3 verdict block for the short-prefix / equal-after-edit pairs (new_swimmer_twins), the
  red badge + alert on Step 3, the card's "same as" choice (alias_of) / "different swimmers", Phase 5 alias mapping.
0.20.35: verdict spec drafted (verdicts/phase3_spec 'two new swimmers of one team...', 4 examples: fold, block short prefix, block equal-after-edit, alias_of / not_twin_of answers).
