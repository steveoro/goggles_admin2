# Result PDFs: re-extract after a layout-profile fix — short design

Approved by Steve on 2026-12-13. To be planned after the DB sync "Fetch production dump" work is closed.

## Intent

A result PDF is extracted (often automatically), Data-Fix shows rows misread by its layout, the layout profile is
fixed and its version raised. Today nothing says which extractions the old profile version produced: the operator
must find each PDF, click **Extract again** on its Sources page, then clear every edited step one at a time
("Rebuild (discard edits)"). Steve wants the stale extractions found for him, the old phase files dropped (with his
approval when they hold his edits) once the improved extraction is in place, and the phases rebuilt from it.

## Goals

- **Outdated by profile version**: a source whose `_meta.profile` / `_meta.profile_version` is older than the current
  version of that profile (`PdfResults::ProfileRegistry`) counts as outdated, like an older `writer_version` today.
  Data-Fix and the Sources PDF page say "Extracted with `fin` v2, current v3".
- **Unedited meetings, automatic**: with automatic PDF extraction on (`automation.auto_pdf_extract`), an outdated
  source whose phases hold no operator edits is re-extracted (forced, the old LT4 backed up as today) and then
  re-prepared by the usual pipeline pass, as soon as the profile version goes up.
- **Edited meetings, on approval**: an inbox line ("N meetings read by an older layout profile") leads to the
  meeting's Data-Fix page, where one button, **Extract again with v3 and rebuild**, asks for confirmation first,
  listing the steps holding edits that may be discarded. After the new extraction, only the phases the new
  extraction changes (stale by their inputs) and the steps built on them are deleted (backed up, as
  `DataFix::Pipeline#invalidate!` does) and rebuilt; the other phases keep their edits.
- With automatic PDF extraction off, every outdated meeting (edited or not) goes through the inbox and the button.

## Non-goals

- No change to how a profile is edited or versioned (YAML or the profile review page).
- No re-extraction of a PDF whose profile is current (the writer-version path stays as it is).

## Anti-goals (a failure even if it works)

- A committed meeting (moved to `results.done`) re-extracted or touched.
- An operator edit discarded without the operator's click.
- A phase the new extraction does not change deleted.
- A profile bump starting a burst of extractions beyond the planner's budget.

## Approaches

1. **Automatic where nothing is lost, approval otherwise** (picked).
2. **Fully automatic** on every profile bump: catches everything, but a fix aimed at one PDF can silently change
   others, and edits would be lost or block.
3. **On request only**, from each meeting's Data-Fix page: predictable, but the operator still hunts the affected
   meetings.

## My calls (Steve can override)

- The automatic re-extraction goes through the existing `SeasonBoard::PdfExtractPlanner` (same budget, same
  Scheduler entry point, origin `auto`), so a profile bump never queues more than its usual outstanding limit.
- The button's confirmation lists every edited step as "may be discarded": which phases the new extraction changes is
  only known after it runs; the unchanged ones are kept.
- "The steps built on them": a rebuilt phase changes the inputs of the phases downstream of it
  (`DataFix::Pipeline::UPSTREAMS`), so those are discarded and rebuilt too, within the same approval.
- "The phases the new extraction changes" is decided by comparing the old LT4 (the backup the forced extraction
  writes) with the new one section by section (header, teams, swimmers, events, results), not by the phases'
  staleness: their 'source' input is the sha256 of the whole file, so any re-extraction makes every phase stale. The
  untouched phases are restamped on the new source (`Pipeline#restamp!`), keeping their edits and staying fresh.
- Shipped as 0.20.16 (0.20.15 went to the other session's FICR relay fix), separate from the still-uncommitted 0.20.14 (DB restore).

## Left to the builder

Where exactly the comparison lives (a small `PdfResults::ProfileStaleness` or next to `Lt4Writer.outdated?`), the
inbox source's name and copy, how the re-extract-and-rebuild is chained (a flag on `PdfExtractJob` or a follow-up
job), and the dry-run visibility in the planner.
