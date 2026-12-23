# Result PDF extraction by word coordinates and layout profiles

This is the default way to turn a result PDF into a Data-Fix source. It reads the words of the PDF with their coordinates, rebuilds rows and columns from the page's own header, and applies a small declarative **layout profile**. No `.txt` file is written, nothing is edited by hand, and no language model ever reads a result row. The older text-based scan (`FormatParser` and its YAML grammars) is still available as the "Legacy scan" card of the PDF page: see [pdf_processing.md](pdf_processing.md).

The design, the measurements and the phase-by-phase history are in `docs/plans/pdf-geometry-extraction-plan.md`.

## Overview and data flow

```
crawler/data/pdfs/<season>/<base>.pdf
   |  pdftotext -tsv                  one word = text + left/top/width/height + page
   v
Geometry::WordSource                  drops rotated margin text
   |  LineBuilder                     words -> lines (clustered by vertical centre)
   |  ColumnBands                     header labels -> column bands, refined from the first data rows
   v
ProfileRegistry (detect per page) --> Profile (YAML, closed schema)
   v
RecordReader                          lines + bands -> events, results, relays, laps, team ranking
   |  LapSolver                       laps by position and by arithmetic, never computed
   v
SourceLink + Validation               crawled FIN link; checks and flags
   v
Lt4Writer                             native LT4, _meta.source = 'pdf_profile'
   v
crawler/data/results.new/<season>/<base>-lt4.json   -->  Data-Fix, as any other source
```

Key points:

- The PDFs of the seasons so far have an exact text layer: `pdftotext -tsv` (poppler) gives each word with its box. The wrapped names and the collisions of the old path came from the `-layout` flattening, not from the PDFs.
- A layout is described once in a profile of at most 80 lines; a new layout does not need a new grammar family. A page of another layout in the same document is simply detected as such.
- Every value is grounded: the validation checks that each printed value of a result comes from the words the record was built from.
- An LLM is used only, and optionally, to improve a *drafted profile* for a layout that no profile matches. Its answer is schema-checked data and is judged by a trial extraction (see [How to add a layout](#how-to-add-a-layout)).

## Entry point and statuses

`PdfResults::Extraction.call(pdf_path:, data_root:, profile: nil, pages: nil, force: false, output_dir: nil)` (`app/strategies/pdf_results/extraction.rb`) is the only entry point. The Sources PDF page (through `PdfExtractJob`), the automatic mode and `rake pdf_results:extract` all use it. It never raises: the result says what happened.

| Status | Meaning |
|---|---|
| `ok` | LT4 written; the report says how well it was read |
| `no_profile` | no layout profile matches on any page: nothing written; **Draft a profile** is the way on |
| `exists` | `results.new/<season>/<base>-lt4.json` is already there: nothing touched |
| `failed` | the PDF could not be read, is outside `pdfs/<season>/`, or the profile asked for (`profile=<id>`) is unknown or invalid: the message says why |

Rules about the output file:

- The PDF must lie in `crawler/data/pdfs/<numeric season>/`; the season is taken from the folder. The output is `results.new/<season>/<pdf base>-lt4.json`.
- It never overwrites without `force`. With `force`, the old file is first copied to `<base>-lt4.orig.json` (`.orig-2` and so on for the next ones), then replaced; the phase files of that source stay and the pipeline sees them as stale (an edited one blocks the source).
- It only replaces a file it wrote itself (`_meta.source == 'pdf_profile'`). A crawled or manifest LT4 with the same name, or an unreadable JSON, is never touched, even with `force`.
- The PDF must sit in `pdfs/<season>`: the season (and the output folder `results.new/<season>`) comes from that folder. A PDF archived to `pdfs.done/<season>` (Files tab **Archive**, or the clean-up once its extraction is committed) is extracted again only after **Move back** (Files tab), from the pages and from `rake pdf_results:extract` alike; `pdf_results:compare_db pdf=...` and `pdf_results:regress` read it where it is (since 0.20.21: `Extraction` with `season_id:` and a temporary `output_dir:`, `ExtractionPaths.pdf_season_id`).
- The meeting header (name, dates, place, URLs) is filled from the crawled data of the same meeting when there is some (`PdfResults::SourceLink`: the `files` of `pdfs/<season>/downloads.json` first (the crawler's `archived` map of `pdfs.done/<season>` is not read), then the JSON with the same base name in `results.new`, `results.done`, `results.backup/<season>/cleanup-*`). The date otherwise comes from the PDF, then from the file name (`YYYY-MM-DD-...`); a PDF that prints no year gives no date of its own.

## How rows and columns are rebuilt

- **Lines.** Words are clustered by their vertical centre (tolerance about 0.35 x the median word height), then sorted: the order of the TSV is not the order of the rows. Words whose height exceeds 1.8 x their width (rotated margin text) are dropped.
- **Bands.** The header row of a page gives the columns. A header label is only a seed: the band is refined from the first data rows, and the edge with the lower variance tells whether the column is left or right aligned. Each word goes to the band it overlaps most (gaps between words cannot separate cells).
- **Header lines.** A header block goes on with the lines under it that are mostly labels, each within 2.5 median word heights of the previous one. A line made only of labels the block does not hold yet joins it up to 3.5 heights below (`HeaderFinder::LABEL_LINE_GAP`: FIN prints `SOCIETA'` alone under the header, farther down on the pages that start with it; without it the team line of each record was read as the end of the swimmer's name); lap labels among them only when the block holds lap labels already (since 0.20.24: Niagara's 1500 m prints its last line of lap labels 2.7 heights down).
- **Lap rows** (0.20.24, `Geometry::LapRows`, `ColumnBands#lap_row`). Niagara prints the later lap labels of its 800 m and 1500 m on lines of their own under the header ("400m … 750m FINALE Punti"; "400m … 900m", "950m … 1450m FINALE Punti"), right-aligned on the lap grid, so they start under the year or under the name. Such a line (lap labels, closed at most by the labels of the final time and of the points, one lap label under no lap label of the first line of lap labels) is a lap row: its lap labels stay out of the columns, which keep the first two header lines (taken in as they were, 0.20.11, they cut the name column and the first name went to the team), and a record line without a letter at the lap level of the row (cumulative and delta lines 3-4, then 5-6) is read under the bands of the row: its lap labels, the final time, the points. Lap labels FIN and FICR stack under their lap columns (FIN's second level on the team line, FICR's lap-only lines) give their lengths from the column as before. While a record has no time yet, a line may follow it one continuation gap farther per lap row (the Veneto layout prints the final time of a 1500 m without laps on the line of FINALE, two blank lines below the team). Before 0.20.24 the 1500 m pages gave no result (a fourth header line seeded a header of its own, with no Pos column), and every 800 m swim with laps lost its 400 m lap (its label stacked third under Anno / Naz).
- **Persistence.** Bands stay in force until the next header row (Niagara prints the header once per event; continuation pages have none).
- **Records.** A record starts at an anchor (a rank, or a lane) and runs to the next one, across lines and across a page break. Labels stacked in one band (name over team) take the lines in order.
- **Laps.** Laps come from the lap columns of the header (their length from the label, no per-distance variant) or from packed lap tokens. A lap value is never computed: a missing cumulative time stays empty and flagged.

## The layout profile

A profile is a YAML file in `app/strategies/pdf_results/profiles/<id>.yml`. The schema is closed (`PdfResults::Profile::Schema` is the authority): an unknown key is refused with its path (`Profile::Invalid`), every regexp must compile and runs with a 0.25 s timeout, and a spec fails on a profile longer than 80 lines. There are no cell-content regexps: the type of a value (timing, year, rank, status, score, category) comes from the engine (`PdfResults::Tokens`).

Keys marked with * are required.

| Key | Meaning |
|---|---|
| `id`* | file name without `.yml`: lowercase letters, digits and `_`, a letter first |
| `name`* | readable name |
| `version`* | integer; a stored profile is replaced only by a higher version |
| `detect`* | how a page is recognised (below) |
| `meeting` | how to read the meeting header |
| `header`* | the column labels of the page header |
| `sections` | the headings that change the context of the rows |
| `ignore` | regexps of page furniture lines to skip |
| `skip_pages` | regexps of a line of a page that holds no results (0.20.45: FICR "Programma Manifestazione", the start lists printed among the results): the whole page is read as nothing, a `skipped` warning names the line ("page skipped: <line>", 0.20.50); the record left open by the page before is closed there (0.20.50) |
| `record`* | how a record starts and continues |
| `relay` | how a relay and its swimmer rows look |
| `defaults` | where the gender and the category come from when the row does not print them |

**`detect`**: `header_labels` (list of strings, case-sensitive substrings that must all be printed), `page_text` (list of regexps on the page lines), `footer_text` (list of regexps). A profile qualifies for a page when a `footer_text` pattern matches, or a `page_text` pattern matches and every `header_labels` entry is printed; among the qualifying profiles the one with the most footer, then page-text, then label hits wins. Header labels alone never decide: they match case-insensitively in the column search, so the label sets of two systems can coincide.

**`meeting`**: `name_lines` (how many first lines are the meeting name; section headings and event titles are skipped; a page number that `detect.footer_text` matches on the same line is cut out: 0.20.55, "28° Trofeo delle Dolomiti  Foglio n. 1"), `pool` (regexp with the named group `pool`), `place_date` (regexp with the named groups `place` and `date`).

**`header`**: `labels` maps a printed label to a field, either `LABEL: {field: rank}` or with an alignment, `{field: name, align: left}` (`left` or `right`; omitted: decided from the data). Matching ignores case and spaces; multi-word labels are allowed; a label printed twice is keyed `POS`, then `POS#2`, and a `POS#2` entry overrides field or alignment for that occurrence. `lap_labels` is a regexp with the named group `len` that makes the matching header labels lap columns (`'^(?<len>\d{2,4}) ?m$'`). `lap_spacing: even` (0.20.29) spreads the laps evenly over the distance whatever their labels say: GoAndSwim prints an 800 m in a 50 m pool every 100 m under labels 50m to 350m, and a 400 m in a 25 m pool every 50 m; the lengths become distance × n / (laps + 1) when the laps are evenly spaced: the distance divides into steps of a multiple of 25 m and, for an individual swim, no time between two laps is 1.75 times their median (a lap missing from the print; a relay's legs differ by nature). Otherwise the labels' lengths stay and the row has a `lap_spacing` warning: Ravenna 2026 prints some 400 m rows with 4 laps out of 7, which became 80, 160, 240 and 320 m before the 0.20.29 final review. The fields are:

`rank lane heat heat_rank name relay_name team year nation category nation_or_category timing score badge_code region ignore`

`ignore` reads a column and drops it; `region` (3-letter regional codes) is read so that a note printed over it is not taken for its value, then dropped; `nation_or_category` is the FIN `NAZ` column, which holds a nation or a category.

**`sections`**: each entry is `{match: <regexp>}`; `event` also accepts `{match: event_title}` (any line `PdfResults::Titles.event` reads as an event title). Named group `cat` (category) and `heat` carry the value. The sections are `event`, `category`, `heat`, `unranked` (rows under it are not classified), `ranking` (`{match: <regexp>, table: <labels>}`, a team ranking table; its labels use the fields `rank team score ignore` and are read into `teamRankings`) and `skip` (0.20.13: a table that holds no results, such as an athletes' points table or a team ranking not wanted in `teamRankings`; its lines are taken as read, find no anchor and change no context, until the next header block of a results table (one with a timing column: the table's own header, as FIN prints one, does not end it; 0.20.19), the next event title or a `ranking` heading, across pages; each skipped heading is a `skipped` warning).

**`ignore`**: list of regexps; a line that matches is skipped.

**`record`**: `anchor` (field or list: the fields whose value starts a record; default `rank`), `status_in` (field or list: the columns that may hold a status such as DSQ instead of a value; default `timing`), `continuation`: `laps` is `delta_row` (the laps are on the row below) or `{token: <regexp>}` (laps packed one per word, with the named groups `len`, `timing` and optionally `delta`); `text: append` (a wrapped cell goes on the line below); `note: dsq_reason` (a note line belongs to the disqualification); `stacked: by_values` (0.20.29: a text label stacked under another, the team under the name, starts on the line of the value stacked like it in another column, the points under the time; the text printed above that line continues the label above: a GoAndSwim name wrapped over two lines, its second line above the team's; with no such value, a no-show prints no points, a lower label over two lines may start with the end of the name or with a team wrapped over two lines: the line goes to the name when the rest is a team of the document and the whole is not (`RecordReader::NameOrTeam`), otherwise the row stays as read with a `name_or_team` warning). Also (0.20.29): `drop` (list of regexps: words no field takes that are read as nothing and count as read, GoAndSwim's ",0" before the points and the lone "-" under every 800 m row; a word a field takes is never dropped) and `peel` (fields a trailing word of a text cell may be moved into although the header prints no column for them: `[nation_or_category]`, GoAndSwim's "ITA" after the name; since 0.20.55 also a nation code printed before the team or alone under another column, see *Cells and spill*).

**`relay`**: `when: {header_has: <label>}` (the page is a relay page when its header holds that label), `swimmer_rows: {count: 4, fields: [name, year, ...]}` (the swimmer rows that follow a relay row and the fields they hold). `swimmer_rows.separator` (0.20.47, DBMEETING "-"): the members are printed on one line below the relay row, "SURNAME Name (00 33 41) - SURNAME Name (00 40 66) - ...", wrapped onto the next line in a name or inside a time; every line of the relay starting left of the name column is member text, read whole (`RecordReader::InlineMembers`), split at the separator word (or a word opening with it, "-NAME"), the words in brackets (leg times, "(SQUAL.)" of a disqualified member) left out of the names; a leg time in brackets, "(00 29 24)" = 29.24, is the member's leg (kept as printed, "00 29 24", so that the validation finds its words on the page; `Tokens.lap_hundredths` reads it, for lap values only), read as the laps of a relay that prints no laps line (Toscana 2020: the brackets are its only splits; a relay printing packed laps keeps those), a word or nothing in the brackets gives no leg, digits making no time ("(00 36 100)") are kept for the lap solver to flag; a wrapped team, printed under the name column, stays the team; a line after an unclosed bracket is the rest of a wrapped time, never a record of its own (its "26" under the rank column started one before); 0.20.50: only when the line's first bracket closes (a row after a line ending on a points cell "(657,31" is a row), and across a page break the line continued is the open record's last one ("(00" last on a page, "26 10)" first under the title and the column header printed again: the title keeps the relay open, the rest of the time joins it); 0.20.52: never a line printing a timing (a relay row printed right after a member line left open, "... (00" with no rest, is a row of its own, on the same page or first on the next one); a relay reading no member is a `relay_swimmers` error (its member text was read elsewhere). `swimmer_rows.marker` (0.20.29, GoAndSwim "~"): a swimmer row opens with that word, up to the legs of the relay event (4 for a 4x50, 6 for a 6x50; else `count`); a line after a swimmer row, until the last swimmer, continues its name (a wrapped name); the marker and the words in brackets (the first leg time, "( 00'28\"12 )", wrapped or not) are read and left out; the years pair with the swimmers in print order whatever their line, from the first line under the relay row on (GoAndSwim prints them one per line, so a wrapped first name pushes the names one line below their years); a relay name wrapped to the line under the relay row, which carries the first year, continues the relay name; the laps printed on the swimmer lines are the relay's own lap rows, not legs (the deltas on the first swimmer's line; a 4x200 prints its second row of cumulative laps on the line below and their deltas on the second swimmer's line).

**`defaults`**: `gender` is `from_event_or_category`, `from_category` or `none`; `category` is `from_row_or_section`, `from_row` or `none`. A gender that cannot be found stays empty: it is never guessed.

### Worked example: `fin`

`profiles/fin.yml` (57 lines) reads the FIN regional results software: heat sheets ("Serie N di M", laps on a delta row) and the "riepilogo" summaries (BATT / CRS / POS columns, category sections, three-line records on the 1500 m). Version 2 adds the layout of the Italian Master championships: each category heading carries the category's base time ("MASTER 30F  TEMPO BASE : 25.98") and is followed by the category's Italian record ("RI 27.27"), an ignored line; the winner who sets a new record has "RI" after the points (see *Status, notes, out of race* below). Version 3 (0.20.19) skips the tables many FIN PDFs print after the races (`sections.skip`): the team ranking ("Classifica società": rank, FIN team code, team, individual and relay points; "CLASSIFICA DI SOCIETA'" in some regional ones) and the athletes' FINA points ("Classifica punti FINA"). Each prints a header of its own with POS, SOCIETA' and PUNTI; before, every row was read as one more relay of the last event, the team code before the team name and the points or the event code after it (1° Trofeo Master Fin Plus Ostia, 2026: 75 coded teams; 23 of 107 FIN PDFs print the team ranking, 20 the FINA points). Version 4 (0.20.20) changes no key: it marks the FIN extractions to make again after an `EventBook` fix (a swim printed twice whose laps have no known length was kept twice: Ostia prints its 100 m Misti pages twice, the Manifestazione Estiva Piemonte 2026 its 800 m and 1500 m as heats and summary). Version 5 (0.20.22): a "NON CLASSIFICATI" section now ends at a ranked row (3° Meeting Albatros SC, 2026: relay heats with no heading between them), and a category heading may end with the gender in words ("MASTER 20M UOMINI", "MASTER 65F DONNE", "MASTER 100X MISTA"; 47 headings of the corpus) or print an "M" before the age ("MASTER M25 DONNE  TEMPO BASE : 25.17", Sicilia 2025) — the words stay in the category and tell the gender — and a relay one may be lowercase ("master 240X"), an age range ("MASTER 120-159  TEMPO BASE : 2'03.40") or a sum with the gender in words ("MASTER 80 MISTA", "master 120 maschi"): before, such a heading was not read, so the "NON CLASSIFICATI" of the category before it ran on over the next one, whose ranked swimmers were stored out of race (12° Trofeo Nuoto Ponente 2026, Campionato Regionale Sardegna 2026, Winter Master 2026), or its text became a DSQ note (8° Sardinia in Water 2025). See *Status, notes, out of race* below. Version 6 (0.20.23) adds no key: the reader changes below (a swim printed in three or four listings, cut or glued names, lanes) change what FIN PDFs give, so their extractions are made again. Version 7 (0.20.25): an "FC" printed right after a swimmer name is the out-of-race marker. Version 8 (0.20.38) adds no key either: a relay swimmer printed without year nor category is read as a swimmer (9° Trofeo Flegreo 2024), two rows of one listing are one swim only with equal names, merged copies keep one flag per code and message.

```yaml
id: fin
name: "FIN regional results (heats and riepilogo)"
version: 4
detect:
  header_labels: [POS, "COGNOME E NOME", NAZ, ARRIVO]
  page_text: ['^Risultati$']
  footer_text: ['^Elaborazione dati a cura della FEDERAZIONE ITALIANA NUOTO']
meeting:
  name_lines: 2
  pool: 'V\. ?(?<pool>25|50) ?m'
  place_date: '^(?<place>[^|/,]+?)(?: \| |, | / )(?<date>[^|/,]*\d[^|]*)$'
header:
  labels:
    POS:              {field: rank}
    "POS#2":          {field: heat_rank}
    CR:               {field: lane}
    BATT:             {field: heat}
    "COGNOME E NOME": {field: name, align: left}
    STAFFETTA:        {field: relay_name, align: left}
    ANNO:             {field: year}
    NAZ:              {field: nation_or_category}
    "SOCIETA'":       {field: team, align: left}
    ARRIVO:           {field: timing, align: right}
    PUNTI:            {field: score}
    Record:           {field: ignore}
    # (CRS, "ARRIVO#2" omitted here: see the file)
  lap_labels: '^(?<len>\d{2,4}) ?m$'
sections:
  event:    {match: event_title}
  category: {match: '^MASTER (?<cat>\d{2,3} ?[MFX])(?: TEMPO BASE : \S+)?$'}
  heat:     {match: '^(?:ACCORP\.\S+ )?Serie (?<heat>(?:\d+|unica)(?: [SD]X)?)(?: di \d+)?$'}
  unranked: {match: '^NON CLASSIFICATI$'}
  skip:     {match: '^(?:Classifica (?:società|punti FINA)|CLASSIFICA DI SOCIETA'')$'}
ignore: ['^Risultati$', '^Pubblicata: ', '^Stampata il ', '^Elaborazione dati a cura', '^tempo MANUALE', '^R[EIMR] \S+$']
record:
  anchor: [rank, lane]               # a relay row has only the lane
  status_in: [timing, rank]
  continuation: {laps: delta_row, text: append, note: dsq_reason}
relay:
  when: {header_has: STAFFETTA}
  swimmer_rows: {count: 4, fields: [name, year, nation_or_category]}
defaults:
  gender: from_event_or_category
  category: from_row_or_section
```

### What the other profiles add

All five are in `app/strategies/pdf_results/profiles/`; the keys added for `goandswim` are listed in the reference above.

- **`dbmeeting`** (version 4 since 0.20.47: the relays, team under "Atleta" and members on one line with `relay.swimmer_rows.separator`, and the relay category headings "Categoria 120 - 159 (B)"; version 3 since 0.20.45: the "Punti" column, after "P.Tab" or between "Tempo" and "P.Tab", is read and dropped, never a lap nor team text): one table per category (`sections.category`), the FIN athlete code in a `badge_code` column, a `region` column, laps printed one per word (`continuation.laps.token`: `-50m00.35.21(35,21)`), "nc" and "fc" rows (0.20.51: a relay ranked "0)", a guest of another region on the Toscana regionals 2020, out of the ranking and without points, is an out-of-race row with its time, as an "fc" row; a bare "0" never is), and the team ranking at the end (`sections.ranking` with its `table`).
- **`niagara`** (51 lines, version 3): detected by `page_text` and a `footer_text` ("Foglio n. N"); name over team (stacked labels), a row of splits under each result (`delta_row`), the DSQ reason on a line of its own, relays introduced by the `Frazionista` label with one row per swimmer. It prints neither category nor gender for individuals in mixed events. Version 2 (0.20.24) adds no key: the reader reads the lines of lap labels under the header of the 800 m and 1500 m as lap rows (see *Lap rows* above), so the 1500 m pages are read (Campionato Regionale Master Veneto 2025, 25° Memorial Bettiol, 2° and 3° Trofeo Città di Verona) and the 800 m swims get their 400 m lap; the Niagara extractions are made again. Version 3 (0.20.55) reads the second layout of the same software, with the title in capitals ("RISULTATI COMPLETI"), the meeting name and "Foglio n. N" on one line, "- 09:30" for "ore 09:30" and the natatoria.com footer: 28° Trofeo delle Dolomiti 2026 and the editions 2023-2025, Cordenons 2026, Trofeo SWIM 2025, Swim&Fun 2025-2026. Its header has no label over the nation, printed before the team ("ITA  BOLZANO NUOTO") or, on the 400, 800 and 1500 m pages, under the year on the line of the team: `record.peel` reads it in both places.
- **`ficr`** (49 lines): the FICR "Riepilogo" listing: lane as a second anchor, category headings with the age range, `unranked` for "Non Classificati", a FINA points column stacked under the time, relay swimmer rows with nation and year. Version 5 (0.20.23) reads the second FICR layout, a riepilogo with no laps ("Pos. / Nominativo / Naz / Anno / Società / Ser. / Cor / Pos / Tempo / Pti. SC / Master", "FINA" for "Master" on some pages: 4° Trofeo Christmas Swim 2026 on some events, 7° Trofeo Gonzaga 2026 throughout, Coppa FIN Calabria 2ª tappa from p. 29): before, the line was no header (5 known labels of 12 words, under the 0.5 coverage) and the bands of the page before read its rows, a third name word moving to the team and the time left unread. "Pos" is the heat position ("Pos." printed as "Pos" over "." stays the rank), "Pti. SC" the team points (ignored), "Master" / "FINA" the points; the status printed again under "Pos" ("NP", "SQ") is taken as a status, with no heat position (a heat-position cell may hold a status, like the rank and timing cells); its category headings may lack "Master" ("M20 Femmine") or come in the meeting's own form ("20F master Femmine", "20M Master Maschi"). Version 4 (0.20.22, a reader change) takes the riepilogo printed after the heat sheets for their summary: its rank is the category rank and the heat sheet's position the heat position (the two were swapped). Version 3 (0.20.22) adds the heat headings of the heat sheets (`heat`: "Serie 05", "» segue Serie 06"): before, the "Non Classificati" closing one heat ran on into the next, whose first swimmers were read unranked and stored out of race (Campionato Indoor, Noci 2026), and the heat-sheet rows had no heat; the heat sheets' page title "Risultati" is ignored (it went into the team of the last row of the page before). Version 2 (0.20.13) skips the two tables some FICR PDFs print after the races, "Punteggio Master" (athlete, category, year, nation, event, team, time, points) and "Classifica per Società" (`sections.skip`): read with the bands of the race page before, their rows became one more result each, the year, nation and event glued to the team (Campionato Indoor, Noci 2026). The PDF stays the source of truth when a FICR crawl exists too: on that meeting the crawl misses one swimmer, leaves every rank empty and prints the categories one band younger. Version 6 (0.20.38) reads the heat headings that print the gender ("Serie 02 Femmine", "» segue Serie 01 Misti": Baldesio 2026, where 166 lines were unknown and the "Non Classificati" rows of one heat ran on into the next). Version 7 (0.20.45) skips the pages of a session programme printed among the results (`skip_pages: ['^Programma Manifestazione$']`: the start lists of Baldesio 2026, pages 88-92, were read as 198 results with the entry times), and names `heat_rank` in `status_in`. Version 9 (0.20.57) reads the place and date line of a meeting of several days ("Milano - Bocconi, dal 19/12/2026 al 20/12/2026": the first day is the date): before, it was an unknown line on every page, the meeting had no date (so no category could be computed from a year of birth), and across a page break it went into the team of a relay printed last on the page.

- **`goandswim`** (0.20.29, version 1; version 3 since 0.20.41): the GoAndSwim result PDFs ("Elaborato da GoAndSwim" in the footer, the detection): one page per event, category and gender, the title after a lone "." with the category in it (". 50 STILE LIBERO MASTER 80 FEMMINILE - Serie LIVELLO D", relays ". 4X50 MISTI STAFFETTA MASTER 100-119 MISTI - Serie ...", some with the gender wrapped to the next line), name over team and time over points (stacked), "ITA" after the name with no column (`record.peel`), ",0" before the points (a lone "0" after them in Ravenna 2026) and a lone "-" under the 800 m rows (`record.drop`), cumulative laps on the row and their deltas on the team line, laps printed evenly over the distance (`header.lap_spacing`), "Non part" (no-show) and "Squalif" (DSQ, the reason on the line below, a long one over two lines) in the ARRIVO column, a name wrapped above the team (`continuation.stacked`), relay swimmers marked "~" with their years in print order (`relay.swimmer_rows.marker`). Measured on De Akker 2026 (183 pages, 702 results: every word read, no error, no warning) and Coopernuoto 2026 (235 pages, 1,321 results, 41 relays with their 164 swimmers: every word read, no error, 5 lap warnings on relays whose bracketed first-leg time sits in the lap band). `pdf_results:regress` reads 15 more GoAndSwim PDFs of seasons 242-262 with it (Riccione, Sassuolo, Ravenna, Maranello, San Marino, the Emilia-Romagna regionals; before, none was read), no other PDF changed; two of them have 2 errors each, rows the PDF prints without a time (Riccione 2024: two ranked rows with ",00" points; San Marino 2026: a relay ranked 999 with ",00"). Against the GoAndSwim crawls of the same meetings: see [`docs/crawler/goandswim_parity.md`](../crawler/goandswim_parity.md). Version 2 (0.20.38, reader changes): the first leg time in brackets is no longer a lap delta of the relay, and a lone time on the team line of a swim with no laps gives no lap but a `lap_unplaced` warning.

## Engine rules that need no key

These apply to every profile; each is documented where it lives (the comments of `profile/schema.rb`). They exist because a real layout needed them, and a change to one must keep the reference outputs of the other families unchanged.

- **Records and pages**
  - A record can span a page break; a reprinted event title or category heading does not close a record split by one (profiles with a lap token only).
  - A line made only of packed lap tokens continues the open record.
  - Heat sheets and "riepilogo" listings of the same event are merged into one result: the summary's rank wins, the heat-sheet rank becomes `heat_rank`. `EventBook` merges two listings of a swim only when their printed laps agree (by length; in order for the laps whose length is unknown, as the two splits of a disqualified 100 m that prints no final time: 0.20.20), and keeps a swim printed twice once. Since 0.20.23 a copy also finds its swim when one listing prints the name cut short (FICR heat sheets cut names at about 20 characters; at least 8 characters, `Tokens.same_or_cut_name?`) and when the copies before it are merged already (a listing printed twice: Lombardia 2026, Buonconsiglio); the merged result keeps the whole name, or the clean one when the longer copy only adds something glued to the cell after a space ("81M", "FC", a heading, a note, a lower-case word after a name in capitals). Two copies printing different lanes are never one swim, and a copy without a time (a no-show) takes a cut name or a merged copy only in the same lane: two no-show relays of one club have nothing else to tell them apart, and two of them in the same lane are told apart by their category; a copy printing a status without a time is the copy, in the same lane, of the one printing the same status with a time (FICR riepilogo "SQ" rows) (`RecordReader::SwimKey`).
  - Two rows of one listing are one swim only when their names are equal, case aside (0.20.38: a listing prints every name at one width, so "ROSSI MARIA" and "ROSSI MARIANNA" of one listing, same year and time, are two swimmers; across listings the cut-name rule stays). Two copies equal apart from case keep the first copy's; merged copies keep one flag per code and message.
  - A multi-heat event with no summary gets the document flag `heat_ranks`: its ranks are positions in the heat. A summary is a listing whose header has a heat or heat-position column, or no lane column, or (0.20.22) a later listing printing without a heat the swims an earlier listing placed in heats (FICR's riepilogo, whose header has the lane and no heat column like its heat sheets): its rank is the category rank, the heat sheet's position becomes the heat position.
  - Skipping (`sections.skip`) ends at the next header block with a timing column (the header of the skipped table itself, with no time column, only sets the bands: FIN prints one over each ranking table), at a line that reads as an event title and holds no time and no points value (a points-table row such as "100 ROSSI … 1500m Stile Libero … 20:25.60" does not end it; since 0.20.57 neither does a row with the points glued to the time, "AQUAMORE ACQUA13 4X50SL 1:49.71(904,20) …", nor a team that reads like an event, "25 SA-FA 2000 SSD - TORINO … 1416,31 16669,32"), or at a `ranking` heading.
- **Cells and spill**
  - A token in a typed band that fails its type goes to the nearest text band on its left, with a `spill` flag.
  - A word of a text column reaching into a typed column moves there only when a label of that column is still free on the line.
  - A word just before a text band starts a cell of that band (Niagara relay names sit far left of their centred label).
  - A value the timing column rejects goes to the label stacked under it (FINA points under "Arrivo").
  - A nation code the header has no column for (0.20.55, `RecordReader::LineCells::LooseNation`, only with `nation_or_category` in `record.peel` and no nation label in the header) is taken out of the line before its words are sorted: the first word of a team column of its own, or the code printed alone under another column, or the last word of a text column holding the team. It must stand apart from the word next to it (the "ASD" closing a long team does not) and be no status. A line printing one is a team line, never the DSQ note of the row above ("BOLZANO NUOTO  ITA" under a no-show).
- **Status, notes, out of race**
  - A run of words with a letter in or after the timing column of a row with a status is its DSQ note; a note right-aligned to the margin counts only when it reaches into the timing column; a text-only line aligned with the text above it is a wrapped team, not a note. An `NC` status with a note is a disqualification.
  - `fc` and `FG` mark out of race (rank column, or past the points); so does a "0)" rank (0.20.51: a guest relay of another region on the Toscana regionals 2020, its time recorded; only with its bracket, never a bare "0"). The "FC" FIN prints right after a swimmer name, inside the name column ("ROSSI Mario  FC USA 1961"), is the marker too, not a part of the name (0.20.25: in a "NON CLASSIFICATI" section and on a heat sheet alike); a team or relay name keeps a closing "FC".
  - **"Non classificati" sections** (0.20.22). A section ends at the next category, heat or event heading, and at the first row printing a rank under the rank column **and** a lane under the lane column (a ranked row: FIN prints relay heats with only an ignored "Pubblicata:" line between them; an unranked row prints only its lane, under the lane column of a heat sheet or under the rank column of a FIN riepilogo). A row printing its own marker follows it: a real disqualification is printed "SQ" (FIN: in the timing column, with the reason on the next line), a no-show "NP", a retirement "RT". An unmarked row takes the section's `NC`, whatever the section holds (one category or a whole heat): with a time it is out of race (a foreign swimmer printed "FC", a team's second relay), without a time a swimmer entered who did not swim (not disqualified, the `NC` marker kept as the note). The operator's rule of 2026-12-18, after a read of the corpus: in the FIN PDFs that print them, the unmarked rows without a time are mostly swimmers with no timed swim anywhere in the meeting (1342 of 1682), while the same PDFs print their disqualifications "SQ".
  - A status printed in the heat-position cell ("NP" / "SQ" in FICR's second layout) is the record's status when no time is printed and neither the time nor the rank cell prints one (0.20.38; before, the row had no status and a `no_timing` flag); since 0.20.45 only for a profile whose `record.status_in` names `heat_rank` (`ficr`, and a drafted profile with a heat-position column; not `fin`, whose second POS column prints none).
  - A record mark printed alone from the timing column on, that no column takes (`Tokens.record_mark?`: `RI` Italian, `RR` regional, `RE` European, `RM` world record), is dropped: it is not part of the team nor a note. `RT` / `RIT` stay statuses (retired).
- **Laps**
  - `LapSolver` solves by position and by arithmetic (cumulative minus previous cumulative equals delta). Printed deltas are checked against their own lap and never moved or corrected; a wrong printed split stays as printed and is flagged.
  - A time in brackets in a lap band is a delta; a time printed only under the full-distance lap label is the final time of a status row, never of a row that did not start (0.20.54: FICR prints on an "NP" row the lap times of another lane of its heat; a record with status DNS keeps no time and no laps); a relay leg time is read once.
  - Deltas printed with no cumulative time give laps with no timing, solved when they add up to the final time; when they do not and none was printed under a lap label (no length), they give no lap and a `lap_unplaced` flag (0.20.38: a stray "53"36" under a 50 m swim of De Akker 2026 became a 25 m lap). Deltas under the lap labels stay laps, unsolved (FICR 800 m pages print the cumulative row above the name, where it is not read).
  - A meeting that takes its splits every 50 m, also in a 25 m pool (0.20.41, `RecordReader::FiftySplits`, after the whole document is read): when at least 5 individual 100 m swims print splits and every one prints exactly one, at 50 m, a value printed on a 50 m individual swim is no lap but a `lap_not_a_split` warning naming it: Emilia-Romagna 2025 (`goandswim`, 9 rows of 50 m butterfly, each a little faster than the final, which ranks and points follow) and the DBMEETING PDFs (`dbmeeting`, which split every 50 m too: the rank points "10,00", "8,00", ... printed between the time and the score, and the "0,00" of out-of-race rows, were read as 25 m laps). On the PDFs of seasons 182-262: 319 values dropped in 7 PDFs, none plausible as a 25 m split. The row flags sit far down the LT4 warnings (cut at 200 lines), so one document flag, `fifty_splits`, put first, sums them up: how many, on which pages, which values (the most frequent first). In practice the evidence holds in most PDFs of every profile (no PDF on disk prints more than one split on a 100 m swim): what decides is a value printed on a 50 m swim, so a new profile whose 50 m swims print real 25 m splits while its 100 m swims print only the 50 m one would lose them; check it when adding a profile. Without that evidence (no 100 m swim, one printing its splits every 25 m, fewer rows) nothing changes; relays are never touched. The longer swims of such a meeting already get 50 m laps from the even spacing. No per-row warning for 50 m laps in a 25 m pool (every row of those PDFs would get one).
- **Titles and statuses** (0.20.29)
  - An event title printed after a lone mark (".", "·", "•", "*" and a space before the distance: GoAndSwim ". 50 STILE LIBERO ...") is read without it.
  - A title line that the `sections.category` pattern also matches ("... MASTER 80 FEMMINILE - Serie") opens the event and sets the category: before, a section line was taken whole as the category and the title was lost.
  - A status printed in two words in the timing column ("Non part", GoAndSwim's no-show) is taken whole; "Squalif" is a disqualification.
  - An event title followed by a line of no known kind that is no record, when the two lines read as the same event with a gender or a category heading the title lacks alone, is read with that line (GoAndSwim relays: ". 4X50 STILE LIBERO STAFFETTA MASTER 100-119 LIVELLO D" / "MASCHILE - Serie"; before the 0.20.29 final review, the relay had no gender nor category and the second line was an unknown line).
  - A DSQ note goes on over the text-only line right below it (GoAndSwim "- Cambio anticipato del terzo" / "frazionista": the second line went into the team). The same holds for a note printed at the end of the row, under the timing column (0.20.57: FICR "Arrivo Irregolare" / "Frazione Rana", "Nuotata Irregolare -" / "Frazione Dorso"), when the line below holds nothing else.
- **Tokens**
  - Ranks printed as `1)`, scores with thousands dots (`75.057,25`), `PATRICK1966` (two words with overlapping boxes), years of two digits.
  - Categories: FICR `A20` is `M20`; `U20` and `U25` stay as printed and the writer resolves a code missing from the season by the age.
- **Relays**
  - A line of text only that starts where the name of the last swimmer row starts, while the relay lacks swimmers, is a swimmer printed without year nor category (0.20.38: the 9° Trofeo Flegreo 2024 read it into the relay name, the relay with three swimmers).
  - A relay swimmer row needs a swimmer-field value in its own column, or one printed at the end of the name (a number inside a team name is not one: FICR "FITNESS CENTER 2021 SSD", the team line under a relay row, read as a swimmer before 0.20.15); a line of values only completes the last swimmer row; a relay whose header has no relay-name column takes the name printed on its relay row.
  - With swimmer rows opened by a marker, a time in brackets under the name (GoAndSwim's first leg time, "( 00'38"09 )", the bracket possibly opened on the line above or closed on the line below) is read, never a lap: it repeats the relay's 50 m lap and was taken for an extra delta (`lap_unplaced` on relays) before 0.20.38. The years pair with the swimmers in print order; a relay where some members print a year and others none gets a `year` warning.
  - With swimmer rows opened by a marker (`relay.swimmer_rows.marker`, GoAndSwim "~"), a line of text only after the last swimmer row is the rest of that swimmer's name, until the team printed again (a line opening with the first words of the relay name), also when the relay lists all its swimmers (0.20.29 final review: Maranello 2026 prints the second given name of a last swimmer on the line below, which went into the relay name and the team).
- **Ranks**
  - A row with no printed rank, tied on time, category and gender with the row above takes its rank. Only profiles that anchor on the lane can have such rows anchored.

## The validation report

`PdfResults::Validation` runs before the writer, and every flag becomes a line of `_meta.warnings` (at most 200). The report card of the PDF page and the console print the same report: pages, events, results, relays, relay swimmers, how the printed ranks are scoped (`category`, `heat`, `event`), the share of words read (overall and on the worst page), errors and warnings, and the first 50 flagged rows (errors first). An extraction is `ok` even with errors in the report: the report is what the operator reads before opening the result in Data-Fix.

| Code | Severity | Meaning |
|---|---|---|
| `ungrounded` | error | "value not found on the page": a printed value with a token missing from the words of its record |
| `no_timing` | error | "no timing and no status" |
| `relay_swimmers` | error (warning when none is printed, but an error with `relay.swimmer_rows.separator`, 0.20.50) | "relay swimmers missing": a number of named members other than the phases of the event |
| `anchors_vs_records` | error | "records do not match the page": the rank anchors of a page differ from its records |
| `coverage` | warning below 98%, error below 90% | "low word coverage": assigned words over the words of a page |
| `no_profile` | warning (page with words and no profile); error (none on any page) | "no profile for the page" |
| `no_event` | error | "result before any event title" |
| `lap_sum` | warning | "laps do not add up to the final time" (no tolerance, only where both sides are printed) |
| `lap_order` | warning | "laps out of order" |
| `lap_token` | warning | "unreadable lap" |
| `lap_missing` | warning | no lap time printed for a length (not translated in the card) |
| `lap_lengths` | warning | lap lengths unknown or not found (not translated in the card) |
| `lap_mismatch` | warning | a printed delta does not add up for its lap (not translated in the card) |
| `lap_unplaced` | warning | printed deltas with no lap to take them (not translated in the card) |
| `rank_order` | warning | "rank out of time order", within the scope of the printed ranks |
| `year` | warning | "implausible birth year": unreadable, or an age outside 16..105 in the FIN reference year |
| `heat_ranks` | warning | "ranks are positions within heats": a multi-heat event with no summary |
| `unknown_line` | warning | "unrecognised line" |
| `spill` | warning | "text moved into the nearest field" |
| `out_of_race` | warning | "out of race" |
| `unused_words` | warning | "words left unused" |
| `duplicate_swim` | error | "same swim read twice": in an individual event, a result with the time of an earlier one and the same swimmer name (case and spacing ignored) or that name cut short (8 characters at least); relays are left out. The sign of a table the profile does not know, read as results |
| `skipped` | warning | "lines skipped (not results)": one per heading of a `sections.skip` table |

What to look at first: errors (a `duplicate_swim` means a page layout the profile does not know: add it to the profile, as `skip` when it holds no results), then the coverage (the worst page tells where), then `unknown_line` and `unused_words` (the layout holds something the profile does not know), then `lap_sum` (often an error printed in the PDF itself: it stays as printed).

## The LT4 output

The file is native layoutType 4: the same keys as a crawled LT4 (`meetingName`, `meetingURL`, `resultsPdfURL`, `dates`, `place`, `poolLength`, `seasonId`, `swimmers`, `teams`, `events`) plus the following. What Data-Fix does with each is in [DATA_STRUCTURES.md](../data_fix/DATA_STRUCTURES.md).

| Key | Where | Meaning |
|---|---|---|
| `_meta` | root | `source: 'pdf_profile'`, `writer_version` (2 since the rows carry `status`; the commit refuses a file written by an older writer, `pdf_extraction_outdated`: extract the PDF again, from **Extract the PDF again** on Step 5 or the commit summary (`DataFix::PdfReextractComponent`) or from the PDF page, which flags the outdated source and forces its **Extract again**; `PdfResults::ExtractionPaths` maps a PDF to its source and back), `profile`, `profile_version`, `pdf_sha256`, `generated_at`, `warnings` (the flags in words) |
| `teamRankings` | root | rows `{pos, team, overall_score}`; always present, possibly empty |
| `ranks` | event | `'heat'` or `'event'` when the printed ranks are not ranks within category and gender; absent otherwise |
| `disqualification_notes` | result | the printed DSQ reason |
| `status` | result | the printed outcome marker, as printed ("NP", "Ass.", "RT", "Squal."; the canonical code, e.g. `NC`, for a status given by a section heading). Data-Fix reads it with `Import::ResultOutcome`: a retired row is stored as disqualified, a no-show or not-classified row is not, its marker kept as the note. A file extracted before this key existed has no marker: extract it again before preparing it |
| `out_of_race` | result | `true` for a swim printed out of competition (status NC with a time, an `fc` marker, or a "0)" rank, 0.20.51) |
| `source_badge` | result | the FIN athlete code some systems print (DBMEETING); kept, Data-Fix reads none |
| swimmer key `\|LAST\|FIRST\|YEAR\|TEAM` | `swimmers` | no gender printed: a leading `\|` and four fields |
| `laps[].swimmer` | relay result | one entry per printed relay swimmer; `delta: ''` when the split is unknown |

Printed ranks may be category ranks, heat positions or whole-event positions. `Validation::RankScope` decides per event; for `heat` and `event` the writer drops `ranking` and marks the event, and Phase 5 ranks each staged program by time on every build. The category is computed from the year of birth when the PDF does not print one, or prints one that is not a category of the season. A relay category is the printed sum of ages read as its band of the season ("100" is 100-119); FIN's label `80X` is the 80-99 band (it was filed as 60-79 before 0.10.124). Phase 5 keeps the printed relay category even when the members' ages give another band, and flags it for review.

## After a layout profile fix: extract again and rebuild

An LT4 records the profile that read the PDF and its version (`_meta.profile`, `_meta.profile_version`). When the profile is fixed and its version raised, the LT4s it wrote with the older version are **outdated** (`PdfResults::ProfileStaleness`; only `results.new`: a committed source in `results.done` never is; a crawled LT4 or one without `profile_version` never is).

- **Data-Fix and the PDF page** show the notice "Extracted with an older version of its layout profile (`fin` v2, now v3)" with **Extract again with v3 and rebuild** (`DataFix::PdfProfileOutdatedComponent`, below the stepper on every step). It posts to `Sources::PdfsController#extract` with `rebuild=1` (always forced): `PdfExtractJob` extracts again (the old LT4 is kept as `-lt4.orig[-N].json`), then, after a successful extraction only, `DataFix::PdfRebuild` compares the old LT4 with the new one section by section (`PdfResults::Lt4Sections`: header = Step 1, `teams` + `teamRankings` = Step 2, `swimmers` = Step 3, events without their rows = Step 4, everything = Step 5) and discards only the steps whose section changed, plus the steps built on them (`DataFix::Pipeline.downstream_of`). The other steps are kept, edits included, and recorded against the new file (`Pipeline#rebase_source!`: the `source` input is the digest of the whole file, so they would look stale otherwise). The confirmation lists the steps holding edits as "may be discarded": which steps change is only known after the extraction. Then the prepare of the source is queued, and it rebuilds the discarded steps. A failed extraction touches nothing; a failed rebuild leaves the new extraction in place and is logged as `datafix.pdf_rebuild_failed` (the steps show stale). A rebuild refused because another owner holds the build lease of the source is tried again every minute, up to 10 times (`DataFixPdfRebuildJob`). The profile versions are read through `ProfileRegistry.current`, which reloads the profiles when a profile file changed on disk: a version bump made by editing the YAML is seen without a restart.
- **Automatically**, with **Automatic result-PDF extraction** on: the planner extracts again, forced and with rebuild, an outdated source whose steps hold no edits (`SeasonBoard::PdfExtractPlanner`, same budget; see *Automatic result-PDF extraction* in [season_board.md](../season_board.md)). A source with edited steps is skipped (`profile_outdated_edited`); an automatic run never discards an edit (one made after the planner looked blocks the source as "source changed under edits" instead). **Needs you** lists every outdated source under *PDFs to extract again* (`Inbox::Sources::PdfProfileOutdated`): as a review item when it waits for you (edited steps, or the switch off), as a notice while its new extraction is queued or when the automation should take it (if it stays, the planner skips it for another rule).

## How to add a layout

### Operator path (no code)

1. **Sources › PDFs**, open the PDF, **Extract**. When no profile matches, the card says so, the PDF gets the **needs a profile** badge and the inbox lists it under "PDFs needing a profile".
2. **Draft a profile**. The deterministic draft (a few seconds on the `pipeline` worker) is built from the page itself: header labels through a dictionary of the names the timing systems use, repeated page and footer lines, category and heat headings, lap columns. Optionally choose an engine (Devin CLI or a local Ollama model): the LLM gets the schema guide, the shipped profiles, the draft, its trial and one or two pages as lines with cells, and answers with a profile only; the answer is validated by `Profile.from_hash` (one corrective retry). Both proposals are judged by a real trial extraction (records against rank-like lines, share of words read, less errors and warnings) and the better one is shown.
3. On the **Profile review** page (`Sources › PDFs › the PDF › Draft a profile`) edit the YAML, press **Try** (the real extraction with the edited profile on every page; summary, first lines not understood, first 30 records; nothing is written), repeat until the score and the records look right. Check the team column of the records: a value printed with no column label (a nation) ends in the team without lowering the score.
4. **Save profile**: it validates the profile and writes `app/strategies/pdf_results/profiles/<id>.yml` (never over an existing id unless "replace" is ticked and the version is higher). Then **Extract the PDF**.
5. **Commit the new file with git**: the profile is code of the application, and a profile that stays untracked on one machine is lost on the next checkout. A profile needs a fixture and a spec before it is kept (next section).

### Developer path

1. A fixture per page type: `bin/rails pdf_results:fixture pdf=<path> page=<n> out=<path under spec/fixtures/pdf_results/>` writes the TSV word boxes of one page. Specs feed these TSV excerpts; they never run `pdftotext`, an LLM or read `crawler/data`.
2. A `spec/strategies/pdf_results/record_reader_<family>_spec.rb` with the fixtures: every anchor becomes a record, the fields of a few rows, a relay, a DSQ note.
3. The `profile_registry_spec` (detection of the new profile on its pages and not on the others) and the schema spec (closed schema, at most 80 lines) must stay green.
4. Run the whole PDF against the dry run (`rake pdf_results:extract ... out=<dir>`): anchors equal records on every page, word coverage at least 98% per page, lap-sum failures under 1% (FIN, Niagara), no ungrounded value. Then read the list of its teams: the score and the coverage count the words read, not the column they went to (28° Trofeo delle Dolomiti 2026: 98.5 with no error, and "ITA BOLZANO NUOTO", "BOLZANO NUOTO ITA" and "BOLZANO NUOTO" as three teams).
5. When a crawled LT4 of the same meeting exists, score against it: `rake pdf_results:score` (below). Remember what the crawler files are valid for.
6. Any engine change this needs must be a general rule (no profile key unless several layouts need it), documented in the comments of `profile/schema.rb`, and must leave the reference outputs of the other families unchanged.

## Rake tasks

| Task | Use |
|---|---|
| `pdf_results:extract pdf=<path> [profile=<id>] [pages=<from>-<to>] [force=1] [out=<dir>]` | extract a PDF; prints the report and the output path; exit 1 on `failed` or `no_profile`. `out=` writes into another folder (dry run). `profile=` reads every page with that profile, like the **Layout profile** menu of the PDF page. |
| `pdf_results:score candidate=<lt4.json> truth=<lt4.json> [limit=<n>\|all]` | scores an extracted LT4 against a truth LT4: result recall, final time, laps, names, teams, DSQ, relays, each next to its target |
| `pdf_results:compare_db (lt4=<lt4.json> \| pdf=<PDF>) meeting_id=<id> [limit=<n>\|all] [out=<file.json>]` | read-only "PDF against DB" report (below); `pdf=` may be in `pdfs/<season>/` or archived in `pdfs.done/<season>/` |
| `pdf_results:compare_crawl pdf=<PDF \| lt4.json> crawl=<lt4.json> [limit=<n>\|all] [out=<file.json>]` | read-only "PDF against crawl" report (below): the PDF LT4 against a crawl LT4 of the same meeting |
| `pdf_results:regress seasons=<id,id> [save=1] [only=<text>] [limit=<n>\|all]` | regression check of the reader: reads every result PDF of `pdfs/<season>/` and `pdfs.done/<season>/` into a temporary folder and compares it with the baseline `tmp/pdf_regress/<season>.json` (flag and report counts, rows paired by event, swimmer, year and time, grouped by the fields that changed, rows removed or added); `save=1` writes the baseline (never over a good one when the season has no PDF). Every baseline is read before the first PDF; a PDF path in a failure message is compared by its file name. Read-only; about 10 minutes for three seasons; run it before committing a change to the reader, a profile or the tokens |
| `pdf_results:gate lt4=<lt4.json> meeting_id=<id> [out=<file.json>]` | read-only check of a prepared re-import before its commit (`DataFix::CorrectionGate`, below); exit 1 when the gate fails |
| `pdf_results:fixture pdf=<path> page=<n> out=<path under spec/fixtures/pdf_results/>` | writes the TSV word boxes of one page as a spec fixture |

```bash
bin/rails pdf_results:extract pdf="crawler/data/pdfs/262/2026-11-01-17°_Memorial_F._Calvino-res.pdf"
bin/rails pdf_results:extract pdf="crawler/data/pdfs/262/<file>.pdf" pages=3-5 out=tmp/pdf_dry
bin/rails pdf_results:score candidate=tmp/pdf_dry/<file>-lt4.json truth=crawler/data/results.done/262/<crawled>-lt4.json
bin/rails pdf_results:compare_db pdf="crawler/data/pdfs/262/<file>.pdf" meeting_id=<id> limit=all out=tmp/report.json
bin/rails pdf_results:compare_crawl pdf="crawler/data/pdfs/262/<file>.pdf" crawl=crawler/data/results.done/262/<crawled>-lt4.json
bin/rails pdf_results:regress seasons=242,252,262 save=1   # baseline, before the change
bin/rails pdf_results:regress seasons=242,252,262          # after it: what changed
bin/rails pdf_results:regress seasons=252 only=Buonconsiglio  # quick loop on one PDF
```

### "PDF against DB"

`rake pdf_results:compare_db` compares what a result PDF prints with the results committed in the local DB for one meeting, and writes nothing (the DB is read with writes prevented; a PDF is extracted into a temporary folder, never into `results.new`). It compares category, gender, rank (skipped where the PDF prints heat or whole-event positions), final time, DSQ flag and note (the PDF side as Data-Fix stores it: a no-show is not disqualified and keeps its marker as the note, so a no-show stored as disqualified by an older import is a difference the re-import corrects), out of race, points, team, laps, relay swimmers and leg times, and lists the rows found on one side only. Rows pair within an event by swimmer (birth year and name, also when FICR cut the name), relays by team, and what is left by a final time unique on both sides (flagged).

The JSON report (`out=`) also lists its `pairs`: one entry per paired row with the DB id it is paired with (result id, or relay id), how it was paired (name, time, relay team) and the fields that differ. It is the last key of the report and is what the correction gate reads.

The report is a console check and writes nothing. Correcting an imported meeting from its PDF is a re-import through Data-Fix (see `docs/operator_guide.md`, *Re-importing a meeting from its result PDF to correct stored data*).

### "PDF against crawl"

`rake pdf_results:compare_crawl` (0.20.26) compares the results of a PDF (extracted into a temporary folder, as `compare_db` does, or an LT4 written from it) with a crawl LT4 of the same meeting, and writes nothing. It runs on `PdfResults::Scoring` (`PdfResults::CrawlComparison`): the PDF is the candidate, the crawl the truth; events pair by code alone, results by swimmer name prefix and year, relays by relay name or team. The output follows `compare_db`: the rows of each side (paired, only in the PDF, only in the crawl), the fields over the pairs (time, category, rank, gender, team, name, DSQ, laps, relay time) with a **PDF empty** and a **Crawl empty** column (only the other side has a value: not compared, not a difference; a FICR riepilogo prints no category rank and no gender, a FICR crawl no rank; laps count laps, not pairs, a lap printed on one side only included; since 0.20.37 a name cut by the PDF counts as equal by the `compare_db` rule, `DbComparison::Names`: cut at 15 characters or more, or on a word boundary), the notes (a field one side leaves empty in every pair; an event code whose printed genders differ, the FICR crawl filing a mixed event as `X`: events with results only, a code noted only when both sides print a gender), the differences by field (times as m'ss.hh) and the rows of one side only. A FIN crawl working copy (LT2 converted to LT4: a swimmer dictionary without `lastName`, ranks as strings) is read from its swimmer keys, its ranks as numbers. It is the measure the FICR crawler items need (backlog K1-K6). On the Indoor 2026 (FICR): SICA ANNA MARIA only in the PDF, every crawl rank empty, ten categories one band younger in the crawl, 1500SL as F and M in the PDF and X in the crawl.

### The correction gate

`rake pdf_results:gate lt4=<lt4.json> meeting_id=<id> [out=<file.json>]` (`DataFix::CorrectionGate`, also the card of the commit summary) compares what the commit of a prepared re-import will do with this report: every DB row of `pairs` must be targeted by exactly one staged row of the same event and time, creates must be rows found only in the PDF, no deletion unless chosen, moves only where the category or gender differs, no team change, badge move or new team, new swimmers only among the PDF-only rows, the same for relays, and the Phase 5 verdict not blocked. It prints the expected outcome and each check with its offending rows, writes nothing but `out=`, and exits 1 on a failed gate. It does not apply to a source that is not a PDF extraction, a result-free source, a new meeting or a meeting without results.

## Measured results

**Source of truth.** Where a result PDF and a crawled file disagree, the PDF is the source of truth (operator decision of 2026-12-06). The benchmark below shows what the crawler files are good for: presence, times, laps, teams and DSQ; not category and rank.

**The unsolved PDFs of season 262** (no crawler file): anchors equal records on every page; word coverage 100% except one page (99%) on the six FIN PDFs (206 pages, 5,143 records). Firenze (DBMEETING): 53 pages, 957 results, 56 ranking rows, coverage 100%. Belluno (Niagara): 40 pages, 1,280 results, 83 relays with 332 swimmers, coverage 99.99%. First real runs into Data-Fix on the development DB (not committed): Campania, 176 results, 1,577 laps, 119 of 126 swimmers matched; Calvino, 517 results, 28 relays, 112 relay swimmers, Phase 5 clean, parity 545/545.

**Against crawler truth** (the four FICR PDFs of season 262: Verolanuova, Saronno, Solidarietà, Sporting):

| Measure | Result | Target |
|---|---|---|
| Result recall | 99.85 / 100 / 100 / 100% | 99% |
| Final time, exact | 100 / 100 / 99.79 / 99.62% | 99.5% |
| Laps present on both sides | 100% in all four (3,282 laps) | 99% |
| Team | 100% | 97% |
| Swimmer name, prefix | 100% | 99% |
| DSQ recall | 7/7, 7/7, 10/10, 8/8 | all |
| Relays | 18/18, 84/84, 18/18, same time | |
| Category | 78-83% | 99% (not met: see below) |
| Rank | 0-49% | 99% (not met: see below) |

Category and rank are not met because the crawler file carries the FICR site's grouping (age by calendar year, both genders ranked together, NP and DSQ rows ranked) while the PDF prints the FIN season categories. Data-Fix recomputed the ranks only of the events marked `ranks: 'heat' | 'event'`, so the meetings committed from the crawler files kept the crawler's category and rank until they are re-imported from their PDF. Exact names: 88% at Verolanuova, because FICR cuts names at about 20 characters.

**Drafted profiles** (the family's own profile hidden; records read by the draft against the hand-written profile): Calvino, Firenze, Belluno, Verolanuova, Campania, Lazio, Sporting, Lalla Cecchi and Flegreo 100%; Sardinia 99.9%; Saronno 99.5%; Solidarietà 99.0%. With an LLM (5 real calls): Devin on Calvino valid at once, equal to the draft; Devin on De Akker (no profile) raised the words read from 84% to 96%; Devin on Verolanuova valid but worse than the draft (a category regexp without the full heading), so the draft was kept; Ollama `gemma4:e4b` on CPU gave no valid profile in two tries (284 s).

**First "PDF against DB" run** on the five meetings with a profile and committed results (Verolanuova, Saronno, Solidarietà, Sporting, Lalla Cecchi): all paired individual results agree on the final time but one (a disqualified 200 m stored with its 100 m split as the time), and every lap present on both sides agrees. It found not-classified and disqualified rows filed one category too low, relays filed under another category and without their swimmers, one relay lost (two relays of one team with the same time), 9 results under the other gender, the laps of 242 results missing (805 laps at Lalla Cecchi) and printed DSQ reasons not stored. The old DB convention of numbering NP and DSQ rows after the timed ones is no longer one: disqualified, NP, out-of-race and timeless rows have rank 0 (`Recompute::CompetitionRanking`), as the PDF prints no rank for them, and `recompute:ranks` settles the rows still numbered.

## Known limits and open points

- **Older families** (Gestman, Bolzano, others) have no profile: they are written on demand, and the legacy scan still reads them. GoAndSwim has one since 0.20.29 (`goandswim`; before, `Titles.event` did not take a title printed after a mark and the drafts read 68-76% of the words). Its relay layout is read from Coopernuoto 2026 and San Marino 2025-2026 (a 4x200 prints its second row of laps between the swimmer lines): a relay printed without its "~" rows has not been seen yet (its text would go into the relay name). The 0.20.29 final review read the 17 GoAndSwim PDFs row by row against the first version and fixed: a title wrapped to the next line (relays of Maranello, Sassuolo and the Emilia-Romagna regionals had no gender and no category), the last relay swimmer's name wrapped below it (it went into the relay name), a DSQ note over two lines (the second line went into the team), a no-show's name wrapped above its team (it went into the team), and laps spaced evenly when some are missing (impossible lengths). Known limits: a nation code touching a long name stays in the name (De Akker 2026: 4 rows of 702, "… POR"; peeling any 3-letter word would also take EVA, IDA, LEA as a nation); the third line of a three-line meeting title (the Emilia-Romagna regionals, "ROMAGNA 2026" on every page) is an unknown line (a warning per page, no row lost); a row printing only some of its laps keeps the lengths of the lap labels, which GoAndSwim does not print for long races (`lap_spacing` warning: about 60 rows in the 17 PDFs, mostly a 200 m to 1500 m missing a lap); a no-show whose two lines of name or team no team of the meeting settles stays as read (`name_or_team` warning: 4 rows); a relay's years are paired with its swimmers in print order (a missing year would shift the rest); a relay whose first leg time in brackets is also read as a lap delta keeps its labels' lap lengths (`lap_unplaced` warning).
- **FICR is a benchmark**: FICR meetings come from the crawler. Names cut at about 20 characters need prefix matching in Data-Fix; FICR-style files without gender headings (Solidarietà) give gender-less rows, resolved in Step 3.
- **A swim printed twice may be read twice** where `EventBook` does not merge the two listings: the report flags each one (`duplicate_swim`). None left in the corpus of seasons 242-262 since 0.20.23 (881 flags in 8 PDFs before); since 0.20.25 no swimmer name keeps an "FC" (the out-of-race marker, above), and none ends in a category code ("... 81M": those copies merge into the clean one).
- **Gender**: Niagara prints no gender for individuals in mixed events (502 swimmer keys at Belluno), left to the Step 3 match; a gender-less swimmer unresolved blocks Phase 3 and Phase 5.
- **Not stored**: lane, heat and heat position have no column in staging or in the result tables; the FIN athlete code (`source_badge`) is kept in the file only; a relay leg without a split is nil in staging but 0 after the commit (the model requires a time).
- A DBMEETING `nc` row keeps its printed time with `disqualified: true`. A wrong split printed in the PDF stays as printed and flagged.
- **Risks left in the engine**: a layout that prints left-aligned notes at the team column under NP rows would read them as team text; blank-rank ties are only anchored when the profile also anchors on the lane; Flegreo page 62 prints the footer over a relay swimmer row (flagged, no data lost: the heat-sheet copy of the relay has all four swimmers).
- **Profile errors** name the refused key path, not where it belongs; the placement hint of the LLM prompt was not retried on a real Ollama model. A local `gemma4:e4b` on CPU is not a reliable engine for a draft.
- **Relays with the same team and time** in one program are both staged now (the second import key ends with `#2`), and relays are bound by time, swimmers and leftover instead of by team only.
- **Corrections of already imported meetings** from their PDFs: a re-import pairs stored results by swimmer and event (also across category, gender and session) and stored relays by team and time, and corrects them in place (see `docs/data_fix/PHASES.md`). Two limits: a relay category printed as `80X` is read as the 80-99 band (check the first January meeting for the age reference year); no relay lap is committed from today's sources.
- The word TSV is not cached: each extraction runs `pdftotext` again (0.15-1.3 s per PDF).
