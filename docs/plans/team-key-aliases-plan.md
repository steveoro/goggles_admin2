# F5: one team printed two ways is one team key (0.20.36)

Status: approved by the operator on 2026-12-20 ("F5 go", rule "Like swimmers"); backlog `docs/plans/results-sources-backlog.md` F5.

## The case

A result PDF prints one team under two names: cut by the column width at two widths ("All Round Sport & Wellne" on the
relay rows, "All Round Sport & Wellnes" on the individual ones) or two spellings ("ASD RARI NANTES Flegrea" / "ASD RN
Flegrea"). Phase 2 gets two team keys; Phase 3 builds two swimmer keys for every swimmer of that team (the team is the
last part of a swimmer key), so Step 3 shows twin cards (43 swimmer pairs at the invernale). 0.20.12 copes downstream
(`DataFix::SharedSwimmerIds#same_swimmer?` with team ids, the committer's same-swimmer reuse); two NEW team keys still
commit as two Team rows.

## The rule (operator, 2026-12-20: "as for the swimmers")

Two team keys of one source are one team:
- automatically when both are bound to the same team id, or both are new and one name is the other cut by the column
  width in the middle of a word (normalised, 15+ characters, `Import::Solvers::MeetingRoster.shortened?`);
- on the operator's answer (Step 2 card) when one is bound and the other new with one name the other cut short, or
  both are new and the cut falls between two words ("<Club> Roma" / "<Club> Roma Nord" may be two clubs): a red
  blocking question, like the swimmers' **SAME NEW SWIMMER?**;
- never when bound to two different team ids, or when either card says "two teams" (`not_twin_of`).
The canonical key of a group: a bound one first, then the longest name, then the first in the list.

## The design

`DataFix::TeamAliases` (pure, `app/services/data_fix/team_aliases.rb`), from the Phase 2 `teams` entries (their
`team_id` and the operator's `alias_of` / `not_twin_of`):
- `aliases(teams)` => `{ alias_key => canonical_key }` (derived on every read, never stored; a group holding two
  different team ids is dropped);
- `twin_pairs(teams)` => the unanswered question pairs; `annotate!(teams)` marks them in memory (`twin_keys`,
  `same_team_as`, `same_team_auto`) for the Step 2 page;
- `apply!(source_hash, aliases)` rewrites a parsed source IN MEMORY (never the file: its digest is an input of every
  phase, and a re-extraction would overwrite it): every string equal to an alias name and the team tail of every
  swimmer key (hash keys too; on a collision the first entry wins and takes the other's missing fields).

Downstream, the source is rewritten right after parsing by the Phase 3 build (`SwimmerSolver#build!`) and the Phase 5
build (`Phase5Populator#load_phase_files!`, before the data integrator and the LT2 normalisation); the relay names
builder maps the source team through the aliases (display only, shared parsed source left untouched). The commit
creates or updates only the canonical teams and gives every alias key its id (`team_committer.store_id`), alias
affiliations skipped. `Digests#project_p2` adds the aliases when there are any (sources without aliases keep their
stamps); a Step 2 save that changes the aliases does not re-stamp phases 3 and 5 (they are rebuilt, or flagged when
edited). `Verdicts::Phase2` blocks on unanswered pairs (`team_twins`), counts alias entries out of the new teams;
`VERDICT_VERSION` 8. The answers are stored like the swimmers' (shared `DataFix::TwinAnswers`, the swimmers
controller moves to it): the latest answer about a pair holds on both cards, `alias_of` names the end of a chain.

## Tasks

1. `DataFix::TeamAliases` + `DataFix::TwinAnswers` (swimmers controller refactored onto it), unit specs.
2. Phase 3 and Phase 5 builds on the rewritten source, relay names builder; specs: one swimmer key and one badge per
   swimmer of a team printed two ways; MIR/MRR team keys canonical.
3. Commit: alias teams never inserted, their keys resolve to the canonical id; digests; spec.
4. Step 2: pill, red badge and alert, the answer select, review filter, verdict block, no re-stamp on an alias change;
   request and verdict specs.
5. Docs (PHASES.md, CHANGELOG 0.20.36, CLAUDE.md line), version bump, full suite, final review.

## Rulings

- The relay enrichment detector (Phase 3 display of relays missing their swimmers) keeps the printed team names:
  display only.
- A Phase 3 or 5 edited before 0.20.36 whose Phase 2 now has aliases becomes "edited and stale" (rebuild to get one
  card per swimmer; the 0.20.12 handling still commits it correctly if kept).
- Splitting an automatic pair ("two teams") is allowed from either card, bound or new (swimmers: new cards only).
- ~~Binding one card of an automatic pair of new keys to a DB team turns the pair into a question~~ (changed by the
  final review): binding one card of a group whose other keys are all new binds the whole group (same team id: still
  one group, nothing to rebuild). A group with another bound key is not followed (rebinding one of two keys bound to
  one team splits them: stale, rebuild). Cost if wrong: a cut key bound to the team of its whole name without a
  question; the pill shows it and "Two teams" splits it.
- A team answer with no other change also confirms the card (as every save of a Step 2 card).
- An alias key still counts as a new team for the "more than 25% new teams" review warning (unchanged rule); it is
  left out of the verdict's new-team count and list.
- The 'matched' count of the Phase 2 verdict counts the bound keys (it was teams minus new; equal when no aliases).

## Review focus

- Two real clubs whose names extend one another (word-boundary cut) never merge without the operator.
- An alias key anywhere downstream (team scores, badges of an edited Phase 3, relay keys) still resolves to the
  canonical team id at commit; no duplicate Team row.
- A source without aliases builds byte-identical phase files and keeps its stamps.
- LT2 sources (rows with `team`) and LT4 sources (teams dict, swimmers dict, results, relay laps) both rewritten.
- An operator answer on Step 2 makes phases 3 and 5 stale (not re-stamped).

## Final review (opus, 2026-12-20)

One Critical and four Important findings, fixed in one pass (each RED then GREEN; full suite after):

- Critical: a later Step 2 save re-stamped 'p2' (aliases included) and hid the staleness of an answer. The groups are
  now an input of their own (`p2_aliases`, `Digests::BUILD_ONLY_INPUTS`), recorded only by a build; a phase built
  before 0.20.36 is judged by `Digests.legacy_stale?` (stale only when a group holds a new key).
- Important: one "two teams" answer or two team ids dropped the whole group. Joins are now made one by one (answers
  first, then the automatic pairs), each skipped when it would put two ids or an apart pair in one group; an answer
  that cannot be joined is asked again; "One team with" drops the "two teams" answers between the two groups.
- Important: the commit used the current groups whatever Phases 3 and 5 were built with: preflight error
  `team_groups_outdated`.
- Important: the correction gate counted alias keys as new teams and affiliations.
- Important (ruled): the 15-character mid-word merge was weak evidence for teams: automatic only from 20 characters
  (`AUTO_LENGTH`), shorter cuts are asked; the automatic pill is yellow.
- Minor re-graded Important: the answer select pre-selected "One team with" on an automatic card, so any save stored an
  answer the operator never gave: an "(automatic)" choice ('auto:') that stores nothing.
- Ruling 4 changed as the reviewer suggested (see Rulings).

Rulings of the fix pass:
- The review fixes are committed with the feature (one commit of 0.20.36): the pre-fix state was never committed.
- A group's "same" answer overrides earlier "two teams" answers between the two groups (the latest answer holds).

Deferred minors (also in `docs/plans/deferred-minors.md`):
- Step 2 speed on hundreds of new keys (norms are now computed once per read; the pair loops stay quadratic).
- `TwinAnswers.store_apart!` writes `not_twin_of` on a bound swimmer card too (harmless, symmetric; undocumented before).
- The commit summary's teams row and the team scores card still count an alias key as new; "Verify via swimmers" is
  empty on an alias card.
- Two new keys equal once normalised (case or punctuation only) are neither joined nor asked.
- The exact-name preflight check still looks up an alias key's name.
- The plan's design section names an `apply!`; the code has `rewrite` (returns a copy).
