# Files tab: Archive / Move back, and the clean-up of leftover manifests and result PDFs — design

Status: design approved in conversation with Steve (2026-12-14); version 0.20.18 (0.20.17 went to the rank
recompute; the next free patch number at release time).

## Intent

The operator tidies a season's working folders from the UI, without a terminal, so that the Season board and the
Sources tabs stop showing files that need no more work. Two folder meanings (Steve's rule):

- **`.done`** (`results.done`, `manifests.done`, `pdfs.done`, `calendar.done`): what was actually used for an import or
  a fix and doesn't need to be processed again. The board reads these folders as "done" (a manifest in
  `manifests.done` counts as extracted; a results file with results in `results.done` makes the automatic PDF
  extraction skip that meeting).
- **`.backup`** (`results.backup/<season>/<run folder>/duplicates/...`): sure duplicates, i.e. identical content to a
  file already processed and kept.

What prompted it: the 8 leftover manifests of `manifests/262`. Investigation (dry run of the clean-up page, read-only):

| Manifest | Today | Why |
|---|---|---|
| UNION WATER CUP (extraction failed, meeting linked) | kept, "edited" | its Data-Fix sources are committed but recorded edits |
| Sporting, Lalla Cecchi | kept, "edited" | same; byte-identical to the archived copies under the meeting's newer FIN names |
| Veneto, Lombardia, Immota Manet, Insubrika | kept, "edited" | same; same name and content already in `manifests.done` (re-downloaded by later crawls) |
| Brunelleschi | kept, name collision | the archived file of that name has different content: a newer manifest from FIN, maybe new data |

The clean-up's `:edited` protection (`Sources::Cleanup::Safety#source_refusal`) ignores that the source is committed,
so the manifest of every meeting ever edited in Data-Fix stays forever.

## Goals

1. **Archive** button on the Files tab: moves a file (and the files that belong with it) from a working season folder
   to its `.done` sibling.
2. **Move back** button on the Files tab, in the `.done` season folders: the reverse.
3. Clean-up changes:
   - the `:edited` protection stops at the commit, in every flow (the clean-up page and the after-crawl tidy-ups);
   - the leftovers of a committed meeting in `results.new` (its `.log` and `.orig` copies) move next to it in
     `results.done`;
   the new rules below run only from the clean-up page (**Sources › Results › Clean up redundant files**), on the
   operator's click:
   - a manifest or result PDF whose content equals a file already in the `.done` folder (any name) goes to `.backup`;
   - a result PDF whose extraction was committed goes to `pdfs.done`;
   - every other result PDF stays listed (unchanged).
4. The crawler's PDF download ledger knows about archived PDFs, so a later crawl of the same meeting does not bring
   an identical copy back.

## Non-goals

- Multi-select / bulk archive (one file per click).
- The Archive button on the other Sources tabs (Results, PDFs, Manifests, Calendars): later, if wanted.
- A download ledger for manifests: a re-downloaded identical manifest is caught by the new duplicate rule.
- New automatic rules: the after-crawl tidy-ups keep their rules (only the `:edited` fix reaches them, C.1); the new
  rules run only from the clean-up page.

## Anti-goals (a failure even if it works)

- Anything deleted or overwritten. Every move is the clean-up's no-clobber move (hard link + unlink).
- A file that may carry new data moved silently: different content under a taken name always stays and is reported.
- A committed meeting looking uncommitted: a results set archived by a commit is never moved back.
- A Data-Fix job losing its files: a source being built or committed is never moved.

## Constraints

- Localhost tool. Every path through `Sources::FileGuard` (inside `crawler/data`, symlinks resolved); never a `.sql`
  file (the Outbox owns them).
- Decided by Steve: the `:edited` fix applies everywhere; the leftovers of committed meetings are included (A, C.5).
- Folder pairs, season subfolders only (`<folder>/<season>/<file>`, season numeric): `results.new` ↔ `results.done`,
  `manifests` ↔ `manifests.done`, `pdfs` ↔ `pdfs.done`, `calendar.new` ↔ `calendar.done`. Dated or backup copies
  (`results.done.2024`, `pdfs.backup`, ...) never take part.
- Same move machinery as the clean-up: `Sources::Cleanup::Mover`, `RunFolder` + `MOVES.txt`, the per-season
  `Sources::Cleanup::ApplyLock` (an Archive / Move back waits for no one: refused while a clean-up apply holds the lock),
  `Sources::Cleanup::Safety` for the busy checks.
- Ops events for every Archive / Move back (`Ops.record_event!`, i18n `ops.events.<kind>`), never failing the move.
- en + it copy (`spec/i18n_parity_spec.rb`), CHANGELOG + version bump, docs (operator guide, `season_board.md` clean-up
  section, `CLAUDE.md` Sources bullet).
- Specs never move the real `crawler/data` files (`Outbox.guard_test_path!` in the Mover already refuses it); FFaker
  names; every Ruby file `# frozen_string_literal: true`. The crawler change gets mocha tests.
- Steve commits; work stays uncommitted on `main`.

## Approaches

1. **Reuse the clean-up machinery** (picked). Archive and Move back are one-file runs of the clean-up's mover with
   its safety checks, lock and `MOVES.txt`. One move path for the app; the safety rules can't drift.
2. A separate small service next to Rename (`Sources::FileEditor`). Less code at first, but it would copy the safety
   rules (busy crawl, lease, pending runs) and diverge from them.

Picked 1: the clean-up already solved the hard parts (no-clobber move, identical-copy handling, undo record, races
with crawls and prepares), and Steve handed the how.

## Design

### A. Archive (working folder → `.done`)

**Where.** A button (archive-box icon, label "Archive", next to Rename and Delete) on a Files tab row of a file right
in a working season folder (`results.new/<s>`, `manifests/<s>`, `pdfs/<s>`, `calendar.new/<s>`). Not shown for: `.sql`
files, the crawler's `pdfs/<s>/downloads.json`, a Data-Fix phase file or a backup / log of an active results set on
its own (they move with their set), anything elsewhere. A backup or log whose set is no longer active is a leftover
(below) and has the button.

**Confirmation** names the destination and every file that goes along, e.g. "Move `X-lt4.json` and 6 more files to
`results.done/262`?" (the list shown).

**What moves together.**
- Results set (`results.new/<s>`): the file clicked plus the other files of its set: the crawled LT2 `<base>.json`, its
  LT4 working copy `<base>-lt4.json`, the phase files `<base>-lt4-phase<N>.json`, the `.orig` / `.orig-N` /
  `.committed` copies and the logs of that set. The set is matched on exact suffixes (as `SeasonBoard::DiskIndex` and
  `Sources::Cleanup::PROTECTED_NAMES` know them), never a bare prefix: `X` and `X-res` (crawl and PDF extraction of
  the same meeting) are two different sets. Offered on the LT2, on the LT4 working copy and on a native LT4
  (`<base>-res-lt4.json` from a PDF extraction).
  - Refused while the source is leased, has a queued/running prepare, extract, build or commit, or is committing
    (`Safety` `:leased` / `:prepare_busy`, stage `committing`), or while a crawl of its FIN id is busy.
  - **Allowed** for a source in review (needs review, blocked, ready to commit) and for one with edits: archiving a
    duplicate the automation prepared is the main use. The confirmation says so ("its Data-Fix steps, with your
    edits, go along").
  - Its rows staged in the local `data_import_*` tables are deleted (as `DataFix::CommitArchiver.purge_staging_rows`
    does). Its `Ops::PipelineSource` row is left as it is (the inbox and the board read the files on disk); the board
    snapshot is invalidated.
- Manifest PDF (`manifests/<s>`): with its `.txt` (`Mover#archive_manifest`).
- Result PDF (`pdfs/<s>`): with its `.txt` / `.log` siblings (`Cleanup::PDFS_EXTENSIONS`); refused while an
  extraction or scan of it is queued or running (`Safety#pdf_scan_refusal`). The crawler learns of it by itself
  (section E).
- Calendar CSV (`calendar.new/<s>`): alone.
- Leftover of a committed (or archived) results set (`results.new/<s>`): a `.log`, `.orig` / `.orig-N` / `.committed`
  copy whose set has its source in `results.done/<s>` and no source, LT4 working copy or phase file left in
  `results.new/<s>`. A commit leaves these behind (`DataFix::CommitArchiver` moves only the source and the phase files).
  It moves alone to `results.done/<s>`, next to its set. A set still active in `results.new` (e.g. a PDF re-import with
  its `.orig` backups) has no leftovers.

**Name already taken in the `.done` folder.** Identical content: the file goes to the run's backup duplicates folder
(the clean-up rule). Different content: refused, nothing moved: "A different file named X is already in
`manifests.done/262`: rename this one first." (Brunelleschi case.) For a set, the check covers every file of the set
before anything moves.

**Record.** One run folder per click, `results.backup/<s>/archive-<UTC time>/` (`RunFolder` with prefix `archive-`, as
the board's handover uses `handover-`), its `MOVES.txt` listing every move; event `sources.file_archived` (data: the
moved files, destination, duplicates). The page returns to the folder with a notice naming the destination.

### B. Move back (`.done` → working folder)

**Where.** A button ("Move back", undo-arrow icon) on a Files tab row of a file right in a `.done` season folder
(`results.done/<s>`, `manifests.done/<s>`, `pdfs.done/<s>`, `calendar.done/<s>`). `pdfs.done` stays read-only for
edit, rename and delete (`Sources::FilePolicy`): Move back is the only action there.

**What moves together.** The same groups as Archive (a results set, a manifest + `.txt`, a PDF + siblings, a CSV).

**Never for a committed results set.** In `results.done`, Move back is offered only for a set the Archive button put
there: the latest move recorded for it in the season's `results.backup/<s>/archive-*` / `moveback-*` `MOVES.txt` files
is an Archive into `results.done` (the files are read once per page render). Every other set there, a commit's or an
old one, has no Move back. (Builder check, my call: the ops rows start on 2026-11-25 and some older commits have no
script matching their base, e.g. season 252 sets without any script and season 222 scripts named
`NNNN-222-<base>.sql`; only the archive record is exact.) Manifests, PDFs and calendar CSVs can always move back.

**Name taken in the working folder.** Any collision refuses (identical or not): "X is already in `pdfs/262`." Nothing
goes to the duplicates folder on a Move back.

**Effects.** A result PDF moved back: the PDFs tab lists it again and it can be extracted. A manifest moved back becomes pending again (the board may ask for its extraction, or the clean-up may
archive it again if its meeting is linked: expected). A results set moved back is a Data-Fix source again.

**Record.** Run folder `results.backup/<s>/moveback-<UTC time>/` with its `MOVES.txt`; event `sources.file_moved_back`.

### C. Clean-up page rules (`Sources::Cleanup::Plan` / `Safety`)

1. **`:edited` stops at the commit, in every flow.** `Safety#source_refusal` no longer returns `:edited` (nor the
   `source_changed_under_edits` refusal) for a row whose stage is `committed`. The lease check stays. `Safety` is
   shared, so the after-crawl tidy-ups (`SeasonBoard::CrawlOutput`, `Sources::CrawlTidy`) then treat an edited
   committed meeting like an unedited one: the re-downloaded manifest and the result-free crawl file of such a meeting
   are tidied by their existing rules (Steve's decision). With only this,
   the dry run of season 262 archives UNION WATER CUP, Sporting and Lalla Cecchi to `manifests.done` and sends Veneto,
   Lombardia, Immota Manet and Insubrika to the duplicates folder; Brunelleschi stays (name collision).
2. **New rule `:duplicate_manifest`.** A manifest PDF of `manifests/<s>` whose content equals a PDF in
   `manifests.done/<s>` under another name (size first, then SHA-256) goes with its `.txt` to
   `<run folder>/duplicates/manifests/` (no meeting link needed: the content was already extracted or archived).
   Checked before `:pending_manifest`. Sporting and Lalla Cecchi then go to `.backup`, not `.done`.
3. **New rule `:committed_pdf`.** A result PDF of `pdfs/<s>` whose LT4 (`PdfResults::ExtractionPaths.lt4_path_for`,
   `<base>-lt4.json`) is in `results.done/<s>` and not in `results.new/<s>` goes with its siblings to `pdfs.done/<s>`.
   Same safety as the PDF rules today (pending extraction or scan, 10-minute age).
4. **New rule `:duplicate_archived_pdf`** (next to `:duplicate_pdf`, which keeps handling identical PDFs inside
   `pdfs/<s>`). A result PDF whose content equals a PDF in `pdfs.done/<s>` (any name) goes to `<run folder>/pdfs/` with
   its siblings. No ledger write: the crawler recognises the archived content by itself (E).
5. **New rule `:committed_leftover`.** Every leftover of `results.new/<s>` (as defined in A) moves to
   `results.done/<s>`; same name taken there: identical → duplicates folder, different → kept and reported. Safety:
   the base's lease / busy checks and the 10-minute age. In season 262 this is most of the folder (61 logs and 13
   `.orig` copies of its 90 files at design time).
6. **Unchanged:** every other result PDF stays listed only (`:result_pdf`): a PDF whose meeting has results only from a
   crawl, or whose content differs from every processed one (the PDF wins over a crawl; a republished PDF may carry
   corrections).

The dry run lists the new rules with their reasons (en/it); Apply re-plans and compares the digest as today.

### D. Re-import corrections stay possible

The extraction reads the season of a PDF from its folder (`pdfs/<season>`, `PdfResults::ExtractionPaths.season_folder`),
so a PDF in `pdfs.done` is extracted again only after a **Move back** (pages and `pdf_results:extract` alike); the docs
say so. (Checked while planning: `Extraction#season_of` is nil for `pdfs.done/<s>`.)

### E. Crawler download ledger (`crawler/server/pdf-ledger.js`)

The crawler itself treats the PDFs of the sibling `pdfs.done/<season>` folder as kept copies; the Rails side never
writes the ledger on Archive or Move back. (Builder check, my call: the crawler reads and rewrites `downloads.json`
around each download without a lock, so a Rails write landing in that window would be lost; refusing Archive while
any crawl runs would block it for long stretches.)

- The ledger gets a second map, `"archived": { "<file>.pdf": { "sha256", "size", "mtimeMs", "aliases": [] } }`, for
  the PDFs of `pdfs.done/<season>`, kept by the crawler alone: before each download it adds the archived PDFs no entry
  knows (hashed lazily), re-hashes one whose size or mtime changed and drops the ones gone (a Move back needs nothing).
  The `files` map keeps its meaning (PDFs of `pdfs/<s>`), so the Ruby readers (`main_names`, `alias!`) are unchanged;
  the Ruby write keeps the unknown key as it is.
- `saveResultPdf`: when no copy in `pdfs/<s>` matches, a download whose content equals an archived PDF (same SHA-256)
  is dropped, action `'archived'` (no copy in `pdfs/<s>`), its name recorded in that entry's aliases. Different content
  under an archived name is a republished PDF: downloaded as today (the operator sees it).

## Left to the builder

- The exact suffix list of a results set (from `DiskIndex` / `Cleanup` regexps), with specs on look-alike bases.
- Icons, button order, the copy wording (en/it), event data keys.
- Whether Archive / Move back are routes on `Sources::FilesController` (`POST /sources/files/archive`,
  `POST /sources/files/move_back`) or a small controller of their own.
- How the Files tab reads the archive records once per page (not per row).

## Review focus (for the plan)

- Look-alike bases: `X` vs `X-res`, a base that is a prefix of another, FIN names with `°`, `^`, commas and brackets.
- A leftover whose set is active again (a re-import writing a new LT4 and `.orig` backups in `results.new`): not a
  leftover.
- The after-crawl tidy-ups after the `:edited` fix: a committed meeting with edits and a fresh crawl output.
- A file changed or gone between the page render and the click (the move re-checks everything).
- A clean-up apply, a crawl or a prepare running at the same time (lock, `Safety`).
- A result PDF with a pending extraction; a ledger missing or corrupt.
- Move back of a set whose commit script was already pushed (`results.sent`), and of an old commit without an ops row.
