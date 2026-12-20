# Backlog: result sources, PDF reading fixes and season coverage

Open work found while fixing the 4° Campionato Italiano Master invernale and the Campionato Indoor (0.20.11-0.20.13, 2026-12-12), plus four development ideas: a FICR crawler that can stand in for the PDF, watchers for the FICR and Go&Swim result archives, and a season workspace for past or other seasons. Nothing here is scheduled yet; each item says what is known, where it lives and what is still to check. Items marked *idea* need a design pass with the operator before any code.

State on 2026-12-20 (code at 0.20.41): every reader and tooling item is done but F7 and F8; the FICR crawl fallback and both external watchers are built (their automatic parts behind switches, off by default); the season workspace is the one development item left. The review minors left by 0.20.21-0.20.36 are being fixed by the deferred-minors sweep (`docs/plans/deferred-minors-sweep-plan.md`, list `docs/plans/deferred-minors.md`): PDF rake tasks (0.20.37), PDF reader (0.20.38), crawls and the crawl fallback (0.20.39), external watchers (0.20.40) done; a reader change asked by the operator on the way (F9, 0.20.41); the Data-Fix minors and the spec focus groups are left (0.20.42, code already mapped in the sweep plan).

| Id | Item | Kind | Status |
|---|---|---|---|
| O3, O5 | Operator queue: rank recomputes of seasons 192 and 202 (O3) and of the other FIN seasons (O5) | operator | done 2026-12-14 |
| O6 | Rank findings left in the seasons of the other federations (67 findings, 27 seasons) | operator | decided 2026-12-18: run the recompute |
| F1 | Niagara 1500 m pages not read | reader fix | done (0.20.24); with it the 400 m lap of the 800 m |
| F2 | Swims read twice in 8 FIN/FICR PDFs (`duplicate_swim`, 882 flags; 939 in 9 before 0.20.20) | reader fix | done: flags gone in 0.20.23 (with F6), the `fin` name-cell "FC" in 0.20.25 |
| F3 | 7° Trofeo Gonzaga PDF read poorly | reader fix | done (0.20.23, with F6) |
| F4 | Small FIN/FICR reader oddities | reader fix | done (0.20.22); four new oddities left (see F4) |
| F5 | Team keys cut at two widths | Data-Fix | done 0.20.36 (`DataFix::TeamAliases`: automatic for two keys bound to one team or two new teams cut mid-word; a red Step 2 question for a new key and a bound one, or a cut between words; plan `docs/plans/team-key-aliases-plan.md`) |
| F6 | Coppa FIN Calabria 2ª tappa PDF: a second FICR layout | reader fix | done (0.20.23): the layout is in most FICR PDFs |
| F7 | One PDF holding two meetings (Coppa FIN Calabria 1ª + 2ª tappa) | reader fix | later |
| F9 | Values printed on 50 m swims of meetings that split every 50 m (Emilia-Romagna 2025; the DBMEETING rank points read as 25 m laps) | reader fix | done (0.20.41, `RecordReader::FiftySplits`); the DBMEETING points column itself is in `deferred-minors.md` |
| F8 | Older layouts as exceptions on a shared base profile (section variants by season) | reader design | measured (2026-12-19): one season variant found (FICR records before 2022-23), 23 older PDFs of other families unread; waits on a need (older seasons checked against their PDFs) |
| T1 | `rake pdf_results:regress`: read every PDF, compare with a baseline | tooling | done (0.20.21) |
| T2 | `rake pdf_results:compare_crawl`: PDF LT4 against a crawl LT4 | tooling | done (0.20.26) |
| K1-K6 | FICR crawler as a reliable fallback | development | done: K3 (0.20.27), K2 and K4 already done by Data-Fix, K1 and K5 for FICR (0.20.28: passed for individual results, relays without category), the `goandswim` profile and K5 for Go&Swim (0.20.29: passed for individual results and relays), K6 (0.20.30 the link and the `auto_crawl_fallback` switch, 0.20.31 the source rule); FICR relays without category or swimmers: decided 2026-12-20, left out when no other source gives their category and members (no guesses), as the Step 1 card already lists them; plan `docs/plans/crawl-fallback-plan.md` |
| W1-W7 | FICR archive watcher | development | done (0.20.32-0.20.34, review minors fixed in 0.20.40): W1 spike done (2026-12-19), W2-W3 and the Check button done (0.20.32: listings matched and stored), W4 done (0.20.33: board flags, "Needs you" questions, **Crawl from FICR**), W5 and W7 done (0.20.34: the opt-in automatic crawl of the sure matches, the "PDF vs crawl" line on the source card instead of a report file; W6 = the K6 source rule, 0.20.31); design `docs/plans/external-watchers-design.md` (approved 2026-12-20: both switches off by default, Go&Swim without a town stays probable), plan `docs/plans/external-watchers-plan.md` |
| G1-G4 | Go&Swim archive watcher | development | done (0.20.29-0.20.34, review minors fixed in 0.20.40): G1 spike done (2026-12-19), G2 done with W2 (0.20.32), G3 with W4 (0.20.33: **Crawl from Go&Swim**) and W5 (0.20.34, automatic crawl); G4 done with K5 (0.20.29) |
| S1-S6 | Season workspace (other and past seasons) | development | idea, postponed to a brainstorm with the operator (2026-12-20): the FIN calendar as the base of every season, maybe a season selector on the board with a two-year calendar of every federation; S5 after S1-S4 |

## Operator queue (no code)

State on 2026-12-18, from the operation history and the Outbox (nothing waits there: every script is applied remotely or archived).

- **O6. Rank findings of the other federations' seasons (decided 2026-12-18: FIN is the reference for every federation, so these seasons get the same `ranks.recompute`; operator run, no code):** the recompute of 2026-12-14 covered the FIN seasons (92-262) and the old seasons 5-15; 21, 22 and 82 had nothing to change. The rank check still has 67 open findings in 27 seasons never recomputed: 6, 8, 10, 12, 14, 34, 43, 54, 91, 101, 111, 114, 121, 123, 131, 134, 141, 144, 151, 153, 161, 165, 171, 175, 181, 191 and 244. They hold 899 results with a wrong rank and 545 rows with a rank where the rule gives 0 (disqualified, out of race or timeless rows; e.g. meeting 77, "4A PROVA REGIONALE CSI": 86). The largest is 244 (428 wrong ranks), then 101 and 111 (about 75 each). The operator's answer: scoring may differ between federations, but FIN, FINA and LEN rank by the same rules (the base times of the federation records are the main difference), so the FIN rule stands for all. The findings were last checked before the recompute (latest 2026-12-14): run the results group of `/health` on these seasons first, then the recompute per season.
- **Done:**
  - O3 and O5, ranks recomputed on 2026-12-14 (dry run, apply and push per season; scripts 0561-0582 applied remotely). Rank updates per season: 92 (76), 102 (228), 112 (537), 122 (752), 132 (1,932), 142 (1,940), 152 (1,743), 162 (1,642), 172 (1,985), 192 (2,571), 202 (27), 212 (519), 222 (2,747), 232 (4,896), 242 (11,672), 252 (1,198), and 5, 7, 9, 11, 13, 15 (45-203 each); 182 and 262 had none left. The open question of O5 (232 and 242 with heat ranks?) was settled by applying the rule there too, the 2025 Herbalife championships (meeting 19985, 4,301 updates) included.
  - O1, invernale (meeting 20186): committed and pushed.
  - O2, Campionato Indoor: extracted again and committed.
  - O4, 9° Trofeo Roma Nuoto Master: extracted again after 0.20.15 and fixed (the FITNESS CENTER 2021 SSD relays have their team back).
  - Every other Data-Fix source of season 262: processed, the 1° Trofeo Master Fin Plus Ostia included (extracted again after 0.20.19 and 0.20.20, committed); `results.new/262` holds no source left.
  - From O3:
    - Calvino and Sardinia.
    - Empty programs deleted in the 10 prefilled seasons and in 172, 182 and 192 (pushed 2026-12-07).
    - Stored no-shows unflagged in 182, 192, 202, 212 and 242 (pushed 2026-12-07).
    - Ranks recomputed for season 182 (pushed 2026-12-07), meeting 20156 (pushed 2026-12-08), meetings 20148 and 20154 (2026-12-13).

## Reader fixes

Found by reading all 275 result PDFs of seasons 242, 252 and 262 with the code before and after 0.20.11-0.20.13 (T1 would make that a tool).

### F1. Niagara 1500 m pages are not read

The header of a Niagara 1500 m page has two more rows of lap labels a little below it ("400m … 900m", "950m … FINALE Punti"). Without them (today) the rows are unknown lines and the results are lost; with them (what the first version of the 0.20.11 header rule did) the first name was read into the team ("NISATO" / "NICOLA DLF NUOTO LIVORNO") and, at Veneto, the time was lost. Results missing today: Campionato Regionale Master Veneto 2025 (100; two copies of the PDF in `pdfs/242`), 25° Memorial Andrea Bettiol (87), 2° Trofeo Città di Verona (32), 3° Trofeo Città di Verona (38, season 252).

- Where: `Geometry::HeaderFinder` (`new_labels?` keeps lap label lines out), `profiles/niagara.yml`, the record continuation of the lap rows.
- Needed: the header block takes the lap label rows as lap bands of the 2nd and 3rd record rows (stacked laps), while the name, team and year bands keep the two first header rows. Fixture: one page of each of the two Veneto and Verona layouts (FFaker names).
- Done when: the four PDFs give their 1500 m results with names, teams, times and laps, and the other Niagara pages read as today (T1).
- 2026-12-18: unchanged. The five files (the two Veneto copies included) still give 0 results in the 1500 m; `Geometry` and `niagara.yml` untouched since 0.20.11.
- Done in 0.20.24 (`niagara` version 2, `docs/plans/pdf-reader-track-plan.md` Tasks 11-12): the lines of lap labels under the header are lap rows (`Geometry::LapRows`, `ColumnBands#lap_row`), out of the columns, and the record lines of their level are read under them; a record without a time may run one gap farther per lap row (the Veneto layout prints the final time on the FINALE line, two blank lines below the team). The five files give their 1500 m (Veneto 100 in each copy, Bettiol 87, Verona 2° 32, Verona 3° 38), and the 800 m swims of the two Verona PDFs their 400 m lap (34 and 50 swims: the "400m" label sat third under Anno / Naz). Their new flags are the PDF's own: cumulative times printed out of order with a "00.00" split (Verona 2° and 3°, 7 swims).
- Left from it: a swimmer name or a team too long for its cell, wrapped onto a second line, is read with the wrapped part in the team ("GIUSEPPE NUOTO VENEZIA SSD", "BRUN A.S.D. PDNTRI", "CSS COORDINAMENTO SERVIZI ITA LO SPORT SSD", flagged `spill`; the four PDFs of F1 report 36, 21, 56 and 80 `spill` flags, not all of them such wraps): on the 400, 800 and 1500 m pages, older than F1. Where: `RecordReader::FieldSheet` (the second text value of the name column goes to the team).

### F2. Swims read twice (`duplicate_swim`, 882 flags in 8 PDFs, none of season 262)

The 0.20.13 check shows swims kept twice by the reader. These are older-season PDFs, imported from crawler files, so nothing is wrong in the DB because of them; they matter for a re-import or a `compare_db`. Counts as first seen (0.20.13) and read again on 2026-12-18 (0.20.20):

| PDF | Flags 0.20.13 | Flags 0.20.20 | Cause seen |
|---|---|---|---|
| 14° Trofeo Buonconsiglio Nuoto (2025) | 509 | 509 | heat sheet (with laps) and summary (no laps) not merged by `EventBook` |
| 15° Trofeo Buonconsiglio (2026) | 360 | 360 | same |
| Manifestazione Estiva Piemonte (2026) | 57 | 1 | heat sheet and category ranking, sometimes with two categories (55M / 70M for the same swim); the 800 m and 1500 m copies merged by 0.20.20, one flag left to check |
| Campionato Regionale Invernale Master Sardegna (2025) | 3 | 3 | to check |
| 13° Trofeo Estivo Puglia (FICR, 2026) | 3 | 3 | the same swim listed under "A20 Under" (NC) and under the Master category |
| Campionato Regionale Master Sicilia (2026) | 3 | 3 | category glued to the name ("CRISTAUDO Bruto Armando 81M") in one listing |
| Campionato Regionale Master Friuli V.G. (2025) | 2 | 2 | "FC" glued to the name in the out-of-race listing |
| Campionato Regionale Master Liguria (2026) | 1 | 0 | gone after 0.20.19 / 0.20.20 |
| 2° Trofeo Cultura dello Sport (2026) | 1 | 1 | to check |

- Where: `RecordReader::EventBook`, the `fin` profile (a trailing category code or `FC` in the name cell), the `ficr` profile ("Under" categories).
- Buonconsiglio: the merge rule the plan first suspected ("one side without laps should count as agreeing") is already how `EventBook#same_known_laps?` / `#same_unknown_laps?` work, and 0.20.20 changed none of its flags: the two listings differ in something else (the merge key, the category, the name?). Diagnose on a page pair before changing the rule; these two PDFs are 869 of the 882 flags.
- Done when: the 8 PDFs report no `duplicate_swim`, and T1 shows no other change.
- Done in 0.20.25 (`fin` version 7, plan Tasks 13-14): the "FC" FIN prints right after a swimmer name is the out-of-race marker, not a part of the name (10 rows in 5 PDFs: Lazio 2025 5, Friuli 2025 2, 9° Flegreo, Liguria 2025, 8° Donato Paradiso; Flegreo's heat-sheet swim is now out of race, the others were already, in a "NON CLASSIFICATI" section). The other name-cell cases were gone with 0.20.23: the Sicilia "81M" copies merge into the clean one, the Puglia "A20 Under" swims into their M20 copy; no name of the corpus ends in a category code.
- Final review of 0.20.25: the rule moved from the name column to the name label (`RecordReader::FieldSheet`): most layouts stack the team under the name in one column, and a team ending in "FC" would have lost it (none in the DB or the corpus; regress unchanged). Left: a swim merged from two copies that both print "FC" carries the out-of-race warning twice (Friuli BROIDO, RAGONE): dedupe the flags in `EventBook#merge`.
- 0.20.23 (F6): every `duplicate_swim` of the corpus is gone (881 → 0). Buonconsiglio (`fin`) prints every swim four times under the same name (each listing twice): the third and fourth copies found the first two merged already and stayed apart; they now merge into the merged copy (the rule F6 added for Lombardia 2026, which prints its relay riepilogo twice). Sicilia 2026 and Friuli 2025 merge too, the clean name kept ("81M", "FC" left out). Still open from this item: the `fin` name cell keeping a trailing category code or "FC" where no second copy exists (Lazio 2025, 15 rows, see F4).

### F3. 7° Trofeo Gonzaga-Memorial Rascaroli (FICR, season 262)

Even with the 0.20.13 skip, the read is poor: 2212 `no_timing` errors, 489 unknown lines, and five events with no result at all (50/100/200 Farfalla, 100/200 Misti). One record takes the team "IL CIGNO COOP.SPORT DIL. 7 4 2 4:21.65 11" (the line before the team ranking page). The meeting is already committed from its FICR crawl (`results.done/262`, script 0537), so this matters for a `compare_db` or a correction run only.

- To check: which page layout gives the rows without time (a second FICR listing type?) and why the five events stay empty.
- 2026-12-18: unchanged (2212 `no_timing`, 489 unknown lines, 1122 errors in 1147 results).
- Done in 0.20.23 (F6): the whole PDF prints the second FICR layout; read now, its five events have their results (1596 results, 0 errors).

### F4. Small oddities (done in 0.20.22)

Done in 0.20.22 (`docs/plans/pdf-reader-track-design.md`, F4): a "Non classificati" section ends at the next heading and at a row printing a rank and a lane; FICR heat headings and the FIN category headings with the gender in words ("MASTER 20M UOMINI") are read. The operator's rule (2026-12-18, revised after the corpus read): an unmarked row of any such section is out of race with a time, a no-show without; a real DSQ prints its own "SQ". The leak also hit the committed Campionato Indoor (meeting 20160: three valid 1500 m swims stored out of race): re-import it.

- ~~FIN relays with a printed rank and a time read with status `NC` (3° Meeting Albatros SC 2026, p. 114: Aquarius Piscina Canosa, Mediterraneo Sport): probably a "NON CLASSIFICATI" section left open for the next listing. Still so with `fin` v4 (4x50 Misti X: Aquarius 2'59.81 rank 4 and Mediterraneo 3'03.88 rank 5, both `NC` and out of race; p. 114 prints them as 1st and 2nd under their own category, after the "NON CLASSIFICATI" of the listing above).~~ Fixed in 0.20.22 (a ranked row ends the section).
- ~~A relay printed under "NON CLASSIFICATI" without marker or time: read as `DSQ` before 0.20.11, `NC` after (Campionato Regionale Master Lazio 2026, Nautilus). Decide the canonical status.~~ Decided 2026-12-18: a no-show (`NC`, not disqualified), like every unmarked untimed row of such a section.
- Foreign swimmers printed "FC" between name and nation ("HARVEY Isabel Danielle FC CAN", Campionato Regionale Master Lazio 2025, 15 rows): the reader keeps "FC" in the name. The outcome is right (timed `NC`: out of race), but the name does not match the swimmer's. Found by the 0.20.22 regress; pre-existing.
- The meeting title read as a swimmer row on the 10° Barbarossa detail pages (FICR, 2026, "Trofeo Del Barbarossa - 3 Memorial Guido Ciardi" with "Lodi, dal 06/06/2026 al 07/06/2026" as the team or a DSQ note): one row per heat block. Pre-existing; 0.20.22 splits it by heat.
- FICR heat headings with the gender ("Serie 02 Femmine", "Serie 01 Maschi": 12° Trofeo Nuoto Master Canottieri Baldesio 2026, 166 lines): not read by the `ficr` `heat` section, so those rows get no heat and the lines stay unknown (the sections there still end at ranked rows). Found by the 0.20.22 final review.
- A second listing of the over-80 swimmers under "master 80 maschi" / "master 80 femmine" (Campionato Regionale Invernale Master Sardegna 2025, 8 headings): not read as a heading (a bare "80" is no individual category), so the line stays an unknown line and the swims keep the category of the "MASTER 80M" listing before. Found by the 0.20.22 regress; pre-existing.
- An "ASSOLUTA" ranking after the category sections (Manifestazione Estiva Piemonte 2026, relays): the heading is not read, so a "NON CLASSIFICATI" section before it runs on and its rows take the category before it, status `NC` and their rank as a lane; each is the copy of a relay of its category section and is dropped as such (a `repeated` warning; the PDF reports 964), so no relay row is wrong today. Found while checking the F6 review fixes (0.20.23).
- ~~A one-decimal time ("9'24.2", Campionato Regionale Master Liguria 2025, 800 m): check it is printed so.~~ Checked 2026-12-18: the PDF prints it so (the whole row, laps included, has one decimal); nothing to fix.

### F6. Coppa FIN Calabria 2ª tappa (FICR, season 252)

Found by the corpus read of 0.20.15. From about p. 29 the PDF prints another FICR layout: columns "Nominativo / Naz / Anno / Società / Ser. / Cor / Pos / Tempo / Pti. SC / Master", no lap columns. The `ficr` profile reads it with the bands of the first layout. The final time lands in a lap, so 19 rows have no time. The title line printed at the top of each page, "COPPA FIN CALABRIA 2026 - 2° TAPPA", is added to the team of the record carried over the page break (18 individual rows and one relay). The PDF also starts with the 1ª tappa (Cosenza, 07/12/2025). The meeting was imported from its FIN crawl, so nothing waits on this. Fix: a second FICR profile, or a variant detected by its header labels, plus the title line as a page-top line.

2026-12-18: unchanged (`ficr` v2): 627 results, 381 errors (716 `no_timing` flags, 369 `spill`).

Done in 0.20.23 (`ficr` version 5, `docs/plans/pdf-reader-track-plan.md` Tasks 9-10), pulled forward by the 4° Trofeo Christmas Swim 2026 (first names glued to teams). The second layout turned out to be printed by most FICR PDFs of the corpus (the whole riepilogo, or some events of it), and its header was never read: 5 known labels of its 12 words. Read now, with its "M20 Femmine" and "20F master Femmine" headings, the status printed again under "Pos", and two more fixes it needed: a swimmer or relay name the heat sheets cut at about 20 characters merges with the riepilogo's whole name, and a swim printed in three listings (Lombardia 2026 prints its relay riepilogo twice) merges once. Calabria: 0 errors left but one, no title in a team; its 78 `rank_order` warnings are the two stages read as one (F7).

Left from it:
- The second line of a disqualification reason read into the team ("SAN CARLO SPORT - MILANO Frazione Dorso", "GONZAGA SPORT CLUB SSD frazionista", "... Irregolare Frazione Rana"): 57 rows in 19 PDFs of seasons 242-262 after 0.20.23, 55 of them FICR (both layouts: Lombardia 2025 10, Nota chi Nuota 2026 8, Pavia 2025 6, Gonzaga 2025 5 and 2026 4, ...), 2 FIN (Lazio 2026). Older than F6; 0.20.23 cleans it where the swim has a clean copy in another listing (a merge keeps the clean team). Where: the line cells' spill rules (`RecordReader::LineCells`), the line under a disqualified row.
- The 3° Trofeo Christmas Swim 2025 heat sheets hold a hidden copy of the first layout's header under their one-line header: the two fuse, and every heat-sheet row gets a `spill` warning (574) although it is read right.

### F7. One PDF holding two meetings (later)

Found by the builder check of `docs/plans/pdf-reader-track-design.md` (2026-12-18). `pdfs/252/2026-03-15-Coppa_FIN_Calabria_-_2ª_tappa-res.pdf` holds the 1ª tappa (pages 1-28, "COPPA FIN CALABRIA 2025 - I° TAPPA", Cosenza 07/12/2025, which has its own file in `pdfs/252`) and the 2ª tappa (pages 29-51, Reggio Calabria 15/03/2026, the F6 layout). Read whole, `RecordReader::EventBook` merges the events of the same name of both stages into one LT4, and the meeting lines come from page 1. Fix: a meeting boundary in the reader (keep the stage the file is named for: page title, place and date line, or the linked meeting). Nothing waits on it (the 2ª tappa was imported from its FIN crawl); today `pages=29-51` reads one stage by hand. Moves up if the season-262 Calabria stages come printed cumulatively again.

### F8. Older layouts as exceptions on a shared base profile (*idea*)

Suggested by Steve (2026-12-19): result-PDF layouts evolve, so going back through the seasons will find more quirks. Keep one shared layout that reads most PDFs of a family as the base, and add the differences of older seasons as exceptions on top of it, instead of bending the base for them. Today a profile is one flat YAML file (closed schema in `profile/schema.rb`, no inheritance) detected by its header labels, page text or footer: a variant would be a copy of the whole file. Two shapes:
- **Section variants in the one profile (Steve's second suggestion, preferred):** the shared profile keeps its sections, and a section that changed over time lists dated alternatives (for example `record.drop` or `sections.category` with an `until: <date>` or `seasons: [...]` entry). The reader picks, per section, the alternative matching the meeting (its date from the page header, else the season folder of the PDF) and the base otherwise. One file, one detection, one `version` for `ProfileStaleness`, one `pdf_results:regress` unit; the merge rule is simple when an alternative replaces its section's key whole (no deep merge). Every alternative needs a `SchemaGuide` description like any key.
- **A whole variant profile:** a profile that `extends: <id>` with only the keys it overrides, detected before its base, with its own `version`. Heavier: two detections to keep apart, and a change to the base reaches the variant silently.

What is known so far: the GoAndSwim PDFs (17, 2024-11 to 2026-11, 0.20.29) were all read by one base; their quirks were per meeting (Ravenna 2026's lone "0", the Emilia-Romagna three-line title), not per season.

Measured 2026-12-19 (`pdf_results:regress seasons=182,192,202,212,222,232 save=1`, first baseline of those seasons in `tmp/pdf_regress/`, 0.20.31 code): of 130 PDFs, 107 read (fin 39, ficr 36, niagara 13, dbmeeting 12, goandswim 7) and 23 match no profile (19 of them in season 192, 2019-20).
- **FICR before 2022-23: the one real season variant found.** In seasons 192 and 212 (2019-2022) a FICR record prints the timing line (laps and final time) *above* the name line, then the lap deltas, the year and the points on lines of their own; 2022-23 (Brunelleschi) already has today's one-line record. Read with today's `ficr` profile, those PDFs flag `no_timing` on 39% (192) to nearly every (212) row, with `lap_mismatch` and `spill` in the hundreds per PDF; from season 232 on the rates are low. First candidate for a dated `record` alternative (`until: 2022-08-31`).
- **The 23 unread PDFs are not one family**: 17 come from one timing program printed through "Microsoft: Print To PDF" (timings as `10'30"00`, a "Gara N" / "Categoria" block, world and Italian records above each event), the others are one of a kind (DXperience, Acrobat, Word, a scan). A new profile for the 17 if older seasons are ever re-imported from their PDFs; not a variant.
- `fin`, `niagara` and `dbmeeting` show no season step: their flag rates in 182-232 are of the same order as in 242-262.
Nothing waits on it: these seasons were imported from their FIN crawls. It pays off only if older seasons are checked against their PDFs (`compare_db`, S1-S6).

### F5. Team keys cut at two widths (done 0.20.36)

Operator's rule (2026-12-20): as for the swimmers after the 0.20.35 review. Phase 2 merges two team keys of one source on its own when both are bound to the same team, or both are new teams and one name is the other cut by the column width (15+ characters, the whole one kept); a new key that is a bound key's name cut short (or the other way round) is a red blocking question on its Step 2 card. Built before the minors sweep (`docs/plans/deferred-minors.md`, approved whole the same day); the season board brainstorm comes after the sweep, the O6 operator run after F5.

0.20.12 handles a swimmer printed under two keys at commit and in Step 3, but the cause is upstream: Phase 2 gets two team keys for one team ("All Round Sport & Wellne" / "All Round Sport & Wellnes", "ASD RARI NANTES Flegrea" / "ASD RN Flegrea": 43 swimmer pairs at the invernale). Idea: Phase 2 proposes to merge a team key into another of the same source when one is a prefix of the other (or they bind to the same team id), and rewrites the swimmer, badge and result keys of the phase files once. Fewer cards to review, no twin keys at all. Needs care with operator edits of the phase files.

## Tooling

### T1. `rake pdf_results:regress`

Done in 0.20.21 (2026-12-18). Measured: 289 PDFs of seasons 242, 252 and 262 (both `pdfs/` and `pdfs.done/`; 258 read, 30 without a profile, 1 damaged), about 9 minutes per run. The baseline is in `tmp/pdf_regress/`; save it again whenever the code it reflects is committed.

What caught the 0.20.11 Niagara regression was a one-off script: read every result PDF of `pdfs/<season>` with the current code, save a summary per PDF (profile, events, each result's page, rank, status, name, team, year, category, timing, lap and swimmer counts, report flag counts), and compare it with a baseline saved before the change.

- `rake pdf_results:regress seasons=242,252,262 [save=1]`: without `save` it compares with the stored baseline (`tmp/pdf_regress/<season>.json`, never under `crawler/data`) and prints, per changed PDF, the removed and added rows paired by event, page, year and time, grouped by changed fields; with `save=1` it writes the baseline. Read-only otherwise; about 15 minutes for 275 PDFs.
- Use: before committing any change to the reader, the profiles or the tokens.

### T2. `rake pdf_results:compare_crawl`

Compare a PDF LT4 with a crawl LT4 of the same meeting (done by hand for the Indoor): rows paired by swimmer (name, year; cut names by prefix as `DbComparison::Names` does), then field by field (team, time, category, rank, DSQ, laps); rows on one side only. Same output style as `compare_db`. It is the measure K1 needs, and the input of the fallback rule (K6).

- Done in 0.20.26 (`PdfResults::CrawlComparison` on `PdfResults::Scoring`, plan Tasks 15-16): `bin/rails pdf_results:compare_crawl pdf=<PDF or PDF LT4> crawl=<crawl LT4> [limit=] [out=]`. On the Indoor it shows the K1-K4 findings: SICA ANNA MARIA only in the PDF, every crawl rank empty (68 PDF ranks), ten categories one band younger in the crawl, 1500SL as F, M in the PDF and X in the crawl.

- Final review of 0.20.26: the FIN crawl working copies (LT2 converted to LT4, 100 of the 110 crawl LT4s on disk: a swimmer dictionary without `lastName`, ranks as strings) paired nothing; they are read now (Lalla Cecchi 2026: 465 of 465 paired), and a value only the crawl has counts under "PDF empty", not as a difference (989 of 1085 "differences" on XXI Solidarietà were FICR riepilogo ranks and genders). Left for K1: a crawl file without results (the manifest LT4 next to the crawl, the LT2 `.json`) gives an all-zero report with no warning; the gender note prints an empty PDF gender as nothing ("50SL: PDF  / crawl F, M"); names the PDF cuts short count as name differences (Saronno 49, Verolanuova 76; compare by prefix as `DbComparison::Names`); a PDF lap the crawl lacks is not counted; `out=` into a missing folder and `limit=-1` end in a backtrace (as `compare_db`).

## 1. FICR crawler as a reliable fallback (*idea*)

Design approved (2026-12-19; providers FICR and Go&Swim, a `goandswim` profile first): `docs/plans/ficr-crawl-fallback-design.md`, plan `docs/plans/crawl-fallback-plan.md`. Done: K3 in 0.20.27 (a FICR crawl's individual categories computed once by Data-Fix's rule; on the five pairs the category differences go from 638 to 0); K2 and K4 need no code (Data-Fix recomputes the ranks per program and splits an `X` event per gender). The K1 spike (2026-12-19) found the cause of six of the seven one-side rows: FICR lists an event's subcategories by the age in the year the season ends but filters each subcategory's rows by the age in the meeting's year, so a swimmer born in a band's boundary year is lost when the lower band is not listed (else crawled one band low); the event summary (`'*'`) has every row. D2 (0.20.28): crawler fixes, K5 for FICR. D3 (0.20.29): the `goandswim` profile (the 17 GoAndSwim PDFs of seasons 242-262 read), the Go&Swim crawler keeps its no-shows, K5 for Go&Swim (`docs/crawler/goandswim_parity.md`). D4 (0.20.30): a provider crawl linked to its board row, the `auto_crawl_fallback` switch. D5 (0.20.31): the source rule (`DataFix::SourceChoice`: the PDF read well first, else the crawl of a provider that passed K5; Step 1 card, board flags, a PDF turning good takes over). The design found that the three meetings of season 262 stuck behind their PDF were Go&Swim (De Akker, Coopernuoto, Riccione), not FICR, and measured the five FICR pairs (rows 3,071 paired of 3,077, times, teams and laps equal, 21% of categories one band younger: FICR's age reference).

The operator decision stays: the PDF is the source of truth. The aim is a FICR crawl close enough to the PDF to replace it when the PDF is missing, has no profile, or its report has errors.

What the Indoor showed (PDF 73 results, crawl 72):

- **K1. Missing rows** (done in 0.20.28: an event's summary is the row set, the subcategories only label it; six of the seven rows were swimmers born in a band's boundary year, which FICR lists by the age at the season's end but filters by the age in the meeting's year; the seventh, a swimmer listed in two overlapping bands, is now one result per entry): SICA Anna Maria (F, 1952, M75, 34'01.67, 4th) is in the PDF and absent from the crawl. Check whether a subcategory is never requested (`requestedCategories` built from `loadSubcategories`) or a results call is cut; compare each event's per-category row count with the summary call (`'*'`) and fall back to the summary rows when they are fewer.
- **K2. Ranks**: "68 valid rows have no position; ranking left empty". The PDF prints ranks per category; the crawler can compute them from the times per event, gender and category (the `Recompute::CompetitionRanking` rule) and mark them as computed.
- **K3. Categories**: ten rows one band younger than printed (CAGNETTA 1962: crawl M60, PDF "M65 Master Maschi 65 - 69"), and `source_category` "30F" on a male swimmer. Check the subcategory-to-row mapping and the age reference year (FIN uses the year the season ends); keep FICR's raw value in `source_category` and let Phase 3 compute the category.
- **K4. Event gender**: the crawl gives one mixed event (`X`) where the PDF has one event per gender. Check how Data-Fix splits it, or split it in the crawler from the swimmers' gender.
- **K5. Parity suite** (Go&Swim done in 0.20.29, `docs/crawler/goandswim_parity.md`: De Akker and Coopernuoto re-crawled, every row the PDF prints with a time pairs, the rows on one side only are rows without a time the site does not publish, rows the PDF does not print, or 4 rows of a reader limit; FICR done in 0.20.28, `docs/crawler/ficr_parity.md`: five meetings re-crawled and compared with `compare_crawl imported=1`, no row on one side only, every individual difference explained; the relays come without category, the site no longer answers per category; mocha fixtures `ficr-boundary.json`, `ficr-overlap.json` from the recorded payloads): recorded FICR API payloads of the reference meetings (Indoor, Verolanuova, Saronno, Sporting, Solidarietà, Gonzaga) as mocha fixtures under `crawler/test`, and the T2 report as the acceptance measure: 0 rows on one side only, and differences only in fields the PDF does not print.
- **K6. Fallback rule**: in the canonical source resolution (where "the PDF wins over a crawled file"), use the crawl when the PDF extraction is `no_profile` or `failed` or its report has errors, and the crawl's site has passed K5. Step 1 shows which source was used and why.

## 2. FICR archive watcher (*idea*)

FIN often publishes only the result PDF, late, while FICR has the results online the same day under its own title ("Campionato indoor open nuoto master - distanze speciali 1500mt" for FIN's "Campionato Indoor"). A recurring job could find them.

- **W1. Listing**: the archive page `https://nuoto.ficr.it/#/NUO/generalschedule/<year>/*/*` is a single-page app; first step, a spike to find the API call behind it (the crawler already talks to `apinuoto.ficr.it/NUO/...`) and what each entry gives (title, dates, place, year/code/meeting ids that build the results URL the `ficr` crawl kind accepts). The year is the year of publication, so one season needs two years (season 262: 2026 and 2027).
  - *Spike done (2026-12-19; answers in `.superpowers/sdd/external-watchers-plan/spike/`, git-ignored).* The archive page reads `https://apinuoto.ficr.it/NUO/mpcache-30/get/schedule/<year>/*/*` (`*` = every organiser and circuit; the app's config also has `mpcache-60/get/comboanni` for the years and `mpcache-30/get/combogeneral/<year>` for the organisers). One request per year: 2026 answers 356 entries (148 KB), each with `Year`, `TeamCode` (the `eqCode` of the results URL), `ID` (the meeting), `Description`, `Data` (dd/mm/yyyy, the first day), `Place` ("Noci,  Dal 22/11/2026 al 22/11/2026": town, then both dates), `pi_LunghezzaVasca` (pool length) and `pi_NumeroCorsie`; so `Year`/`TeamCode`/`ID` build the URL the `ficr` crawl kind accepts. Every sport the site's swimming section covers is listed (lifesaving, youth, other federations): 29 of 356 titles say "master". The titles come double-encoded (`25Â°Trofeo Master CittÃ `: UTF-8 read as Latin-1, to undo before matching). A first matcher (same dates ±1 day, a common word of the town, then a distinctive common word of the name) over the 95 entries from 2026-09-01 against the 123 rows of season 262: 11 *sure* (all right, the Indoor "Campionato indoor open nuoto master - distanze speciali 1500mt" included), 3 *probable* (same dates and town: one right, "Swim Mi Cup" for "Swimmicup"; two wrong, a youth meet and the "Winter Cup" in the town of a FIN meeting of the same day), 81 unmatched (no FIN row). Two meetings of 19-20 December (Buon Natale Master, Swimmicup) were on FICR while their FIN rows held the structure only: the case the watcher is for.
- **W2. Matching** with the FIN calendar rows of the season (board rows, `calendars`, the newest "Eventi" CSV), in the style of `SeasonBoard::CalendarIndex`: same dates (one day of margin) and same place first; names only as a second signal, after normalization (lower case, no accents, no stop words such as "trofeo", "master", ordinals, years) with a token overlap score. Verdicts: *sure* (one candidate on date, place and name), *probable* (date and place, names apart), *ambiguous* (several candidates), *unmatched* (no FIN row: other federations, other sports; kept, never shown again once dismissed).
- **W3. Store**: an ops table (`external_listings`: site, external id, title, dates, place, url, season, matched FIN id, verdict, status, first and last seen), so a listing is matched once and a dismissal survives.
- **W4. What the operator sees**: a board flag on the row ("results on FICR", with the link) and a "Needs you" item for each *probable* or *ambiguous* match (confirm, pick, dismiss). A *sure* match of a past meeting without results in the DB gets a **Crawl** button that queues a `SourceCrawlJob` with the FICR URL.
- **W5. Automation**: opt-in switch (`DataFix::Automation` key `auto_external_watch`, off by default), honoured by `ADMIN2_AUTOMATION=0`. With it on, a *sure* match is crawled automatically within the existing crawl budget (`CrawlBudget`), one crawl at a time; never a prepare of a crawl when the meeting has a result PDF (the PDF stays first, K6).
- **W6. Schedule**: once a day (`config/recurring.yml`, `background` queue, the crawl concurrency key), plus a button on the board. One listing request per year per run.
- **W7. After a crawl**: when the meeting also has a PDF LT4, run T2 and keep the report next to the source, so the operator sees how far the two are apart.

## 3. Go&Swim archive watcher (*idea*)

Same design as W1-W7 for `https://risultati.goandswim.it/`, reusing the matcher, the table and the inbox item (one adapter per site).

- **G1. Listing**: spike to find the public event list behind the home page (the crawler already uses `GasRestApi/publicevent/GetEventById` and `publiceventrace/getbyevent`; a list or search endpoint is likely). Event ids build the `.../evento/<id>` URL the `goandswim` crawl kind accepts.
  - *Spike done (2026-12-19).* `https://risultati.goandswim.it/GasRestApi/publicevent/geteventlist` (the home page's list; `getactualeventlist` holds the current ones) answers every event in one request: 650 (272 KB, 2016-04 to 2026-12), each with `eventId` (the `.../evento/<id>` URL of the `goandswim` crawl kind), `eventDescription`, `startDate`, `endDate`, `committee` (the organiser), `swimSeasonId` ("26-27": the season, so no year arithmetic), `location` (always "-": no town to match on), `lastUpdateDate`, `visibleFrom`/`visibleTo`. Seasons 24-25 and 25-26 hold exactly 100 events each: maybe a cap of the list (to check before relying on it for past seasons). Matching on dates ±1 day and a distinctive common word of the name, 25 events of 26-27 against season 262: 5 matched by name, 3 right (Riccione, Coopernuoto, De Akker, the three meetings stuck behind their PDF in 0.20.29), 2 wrong on the word "Natale" alone (a Christmas trophy of another organiser on the next day); the edition number ("22°", "14°") is the strongest name signal, seasonal words ("natale") must not count alone. Most Go&Swim events are UISP and youth meets.
- **G2. Matching**: as W2. Go&Swim titles are often closer to FIN's ("23° Trofeo De Akker").
- **G3. Why it matters**: until 0.20.29 the Go&Swim PDFs had no layout profile, so for those meetings the crawl was the main source; the `goandswim` profile now reads them, and the crawl is their fallback. Season 262: De Akker was committed from its Go&Swim crawl (script 0475); Coopernuoto has a Go&Swim crawl in `results.done` next to the FIN file committed as script 0438 (to check which one gave the results).
- **G4. Parity**: done with K5 in 0.20.29 (`docs/crawler/goandswim_parity.md`).

## 4. Season workspace (*idea*)

The season board shows only the latest season (`SeasonBoard::Builder.latest_season`), with automation built around it; `/health` covers every season but only for DB checks. Working on another season (a past one being completed, or the next one being set up) means piecing together Sources, Health, Data-Fix and the Outbox by hand.

Proposal: a separate page, **Season workspace** (`/seasons/:id/workspace`, sidebar under Data quality), not a season switch on the board: the board's planner, re-checks and watcher are current-season machinery and must not run on a past season.

- **S1. Overview per meeting** (one row per FIN calendar row of the season, plus DB meetings without a calendar row and sources on disk without either): *in* (meeting with results in the DB, nothing pending), *missing* (calendar row without meeting, meeting without results, results without laps or relay swimmers where the source has them), *to fix* (open health findings, `compare_db` differences for a meeting with a result PDF, a PDF report with errors), *pending* (sources in `results.new`, SQL in the Outbox not pushed). Filters as on the board; counts at the top.
- **S2. Deep scan**: a `SeasonScanJob` on the `maintenance` queue builds the snapshot (`Ops::Snapshot` `season_scan:<id>`) from the existing indexes (`SeasonBoard::DbIndex`, `DiskIndex`), the health findings of the season, `PdfResults::DbComparison` for each meeting with a result PDF and its extraction report, the Outbox registry, and W3 when it exists. **Scan** button and the time of the last scan; the page reads only the snapshot.
- **S3. Actions**: the board's actions (crawl, extract, prepare, open in Data-Fix, open in Sources) and the health **Fix** buttons, every one an operator click: no automation on a season that is not the board's. Same guards (`Drift::Gate`, `DataFix::Guards`).
- **S4. Season choice**: one setting per operator (ops setting, like `sources.season_id`), so Sources and the workspace open on the same season.
- **S5. External results**: for a past season, W1-W2 and G1-G2 run on demand from the workspace (a FICR or Go&Swim listing of that season's years), to find results never imported. After S1-S4 (operator, 2026-12-20).
- **S6. Done when**: for season 252 (closed) the page lists what is in, missing and to fix without any manual lookup, and the numbers match the health report and the disk.

**Operator's direction (2026-12-20), to brainstorm before any design:** the FIN calendar is the base list of meetings in every season. A later redesign of the season board itself could replace the separate page: a season selector, and one calendar per sporting year pair ("2025-2026", "2026-2027", ...) that gathers the meetings of every season falling in that range, whatever the federation, each meeting with a short badge of its federation (FIN, FINA, LEN, CSI, UISP) in a colour per season type (goggles_main may already do something similar for the season type). It touches the board pages and its background jobs (planner, re-checks and watchers are built around the latest FIN season), so it waits for that brainstorm; S5 comes after S1-S4.

## Order suggested

Next, in this order (2026-12-20):

1. **0.20.42**: the Data-Fix minors (cut-name swimmers of 0.20.35, team keys of 0.20.36) and the spec focus groups, as listed in `docs/plans/deferred-minors.md`; the code of each line is mapped in the sweep plan ("0.20.42 notes").
2. **The whole suite once** (`SKIP_SYSTEM=1 bundle exec rspec`), at the end of the sweep.
3. **O6**: the operator's rank recompute of the other federations' seasons.
4. **S1-S6**: the season board brainstorm with the operator (the FIN calendar as the base of every season), once no deferred minor is left.
5. Later: F7 (one PDF holding two meetings), F8 (season variants of a layout, when a second one shows up), the DBMEETING points column (`deferred-minors.md`).

The reader track (T1, F4, F1, F2, F6 + F3, T2) is done; its design and plan stay in `docs/plans/pdf-reader-track-design.md` and `docs/plans/pdf-reader-track-plan.md`.
