# Operator guide

How to run admin2 day to day: from a meeting published by FIN to its results on the live site. This page is the routine in plain words; each section links the technical page with every rule and state.

admin2 runs only on your own computer. It works on a **local copy of the production database**: you check and commit the data here first, then **push** their SQL scripts to the production API, which queues them and runs them on the server. Nothing reaches production without your click on **Push**.

## The routine at a glance

1. Sign in.
2. Open the **Dashboard** and read **Needs you**.
3. Open the **Season board** for the current season.
4. Let the crawls and the automatic preparation run (or start them yourself).
5. Review the meeting in the **Data-Fix** steps when it asks for it.
6. Open the **Commit summary** and press **Commit**.
7. Read the **Commit report**.
8. Push the script from the **Outbox**.
9. Confirm: the script shows **applied** and the **DB sync** check stays green (no **DB sync** pill of its own in the top bar).

The sections below follow the same order.

## 1. Sign in

Open the app in the browser on your computer and sign in with your admin account. admin2 checks your password on the local database, then asks the API configured in Settings (normally production) for a token (shown in the top bar as the **API target**).

If the API can't be reached (wrong URL, server down), you still get in, but in an **API-offline** session: a banner says so, and only the pages that need no API open (Dashboard, Outbox, DB sync, Settings, Remote writes). Fix the API URL in **System > Settings**, then sign in again.

The top bar shows, from left to right: the API target, the **status pills** (API, crawler, jobs, live updates, FIN watcher, ops DB, DB sync: a single green **All OK** pill while every check is fine, otherwise one pill per check needing attention plus an **N OK** pill for the others; hover one to read it; the OK pill opens the dashboard System column), a search button (**Ctrl+K**, see [Finding things](#finding-things)), the theme toggle and your user menu (language, version, log out).

## 2. Dashboard: what needs you

The Dashboard (`/`) is the first page after the sign-in. It never waits for the API: every value comes from the last background check.

- **Needs you**: one line per thing waiting for you, with one button each, most urgent first: blockers (for example a red DB sync), failed jobs, scripts to push, meetings to review or ready to commit, crawls and extractions to start, notices. A line disappears by itself when its cause is gone.
- **In progress**: crawls, extractions, preparations and other background jobs running or queued.
- **Season progress**: how many meetings of the current season are in each state; a chip opens the Season board filtered on that state.
- **System status**, **Data health**, **Counters** and the latest **Activity** (every commit, push, purge and job is logged; **Activity** lists them all).

Details: [dashboard.md](dashboard.md).

## 3. Season board

**Import > Season board** shows the current FIN Masters season: one row per row of the FIN "Riepilogo Eventi" page, the local meeting linked to it, its **state** and **one next action**. A watcher reads the FIN page every hour; when it changes and something can be crawled, an alert appears on every open page (see [After a FIN change](#after-a-fin-change)). A meeting FIN removed from its page stays on the board, flagged **removed from FIN**, while local files or a calendar row exist for it. Pending files whose FIN id is on no row (a meeting listed only on the FIN "Eventi" calendar) are listed under the rows, each with **Open in Sources**, **Open in Data-Fix** and **Prepare**.

The usual path of a row: **Not crawled** → (crawl) → **Manifest to extract** or **Results ready** → (preparation) → **Ready to commit** or **Needs review at step N** → (commit) → **SQL to push** → (push) → **Done**.

**Years.** The board shows the seasons of one championship year ("2026/2027": FIN 262 and LEN 253): **Years ...** in the header picks another pair, remembered. The current pair is the FIN board with the LEN / FINA rows of its year slotted in by date; a past pair lists the meetings of its seasons with a federation badge and a status (*pending*, *missing*, *upcoming*, *in*, *cancelled*), read-only except **Prepare** and **Open in Data-Fix** on a file waiting in `results.new`. Nothing automatic acts on a past pair. Details: *Year pairs* in [season_board.md](season_board.md).

**Catching up a past pair** (0.20.53; e.g. 2023/2024, whose FIN crawls and result PDFs were never imported). Dashboard: the item "2023/2024: sources waiting" opens the pair on the board.

1. Press **Prepare all**: the result PDFs of the meetings without results are read, every waiting source holding results is prepared up to step 4, and the oldest one is staged (Phase 5), all in the background behind every other job. The staging waits while the current season has sources in progress: commit those first.
2. Review and commit **the oldest meeting first**: its row says **ready to commit** (**Commit**) or **needs review** (**Open in Data-Fix**); then **Push** from the Outbox.
3. Press **Prepare all** again: the next one is staged (and the sources whose matches the commit changed are refreshed). Repeat until the pair has nothing waiting.

A source whose meeting already has results stops after step 1 (*already in the DB*): it is a re-import, one at a time by hand (see [Re-importing a meeting](#re-importing-a-meeting-from-its-result-pdf-to-correct-stored-data)). A row *waits for an earlier commit* clears when that commit is done and **Prepare all** is pressed again.

Details, every state and button: [season_board.md](season_board.md).

## 4. Crawls and automatic preparation

With the automation on (the default), most of the work happens by itself:

- after a FIN change the FIN **"Eventi" calendar** is crawled (it gives a link to the meetings that have none on the "Riepilogo Eventi" page), then each **new or changed** meeting with a link is **crawled** (results page, result PDFs, manifest PDF); the "Eventi" calendar is also crawled once a day;
- every **past meeting still without results** is crawled again by itself, every 6 hours during the week after the meeting, then once a day, also when it is in review or ready to commit with its structure only: no need to crawl the calendar by hand to find new results. **Check for results** on the row does it now; the row then says what the FIN page gave (results, result PDF, manifest only, nothing yet). The FIN "Eventi" page stands in for the "Riepilogo Eventi" one when that has no link or dropped the meeting. When the results arrive for a meeting already prepared with its structure only, the board switches it to the results by itself (or, when you edited a step, flags it **results arrived** with the button **Switch to the results**: your edits are kept in `results.backup`);
- a manifest PDF is **extracted** by the LLM engine into a meeting structure; a result PDF is extracted too, only if you turned on the optional **Automatic result-PDF extraction** (see [Result PDFs](#result-pdfs));
- every source is **prepared**: the Data-Fix steps 1-5 are built and checked in the background, and the row becomes **Ready to commit · +2 teams, +37 swimmers**, **Needs review at step N · K issues** or **Preparation failed at step N**.

The automation never commits and never pushes: those two clicks are always yours.

You can also act yourself on any row: **Crawl**, **Extract manifest**, **Prepare**, **Retry**, and the **Auto-prepare** switch (off = the automation never prepares that meeting). The board remembers the state chip you chose (also after a button or a switch); **All** clears it. A link to one meeting's row (from the Outbox, Sources, a health finding) shows the whole board when that chip would hide the row. A crawl takes a while (the FIN server is slow: allow up to 30 minutes for a big meeting) and only one crawl runs at a time; the row shows when it is queued or running.

Meetings that are not on the FIN calendar (Microplus, FICR, Go&Swim, PDF results) start from **Sources** instead: see [Sources](#sources).

### After a FIN change

1. The watcher sees the change. If there is something to crawl, the alert appears; it says what the automation is doing ("calendar crawl queued", "2 meetings being crawled", "waiting for: ...").
2. The "Eventi" calendar is crawled, then only the new or changed meetings, one at a time; then they are prepared.
3. When every new or changed meeting with a link is in the pipeline (ready to commit, needs review, failed and shown in **Needs you**, already committed, cancelled, or held by you), **the alert closes by itself** in every tab. Then go on as usual from **Needs you** or the board: review, commit, push.

What still needs you: a meeting whose crawl keeps failing (the alert stays until it works or you handle it: press **Crawl** on its row), a meeting with a local meeting on its dates not linked yet (**Link to meeting...** or **Crawl**), a meeting FIN published results for while you have it in review (listed in the notice; the re-check crawls it by itself, or press **Check for results** on its row), a failed automatic "Eventi" calendar crawl (**Retry** in **Needs you**), everything after the preparation (review, commit, push). Your own crawls always go before the automatic ones, and at most 15 automatic crawls wait at any time.

A change with **nothing to crawl** (meetings removed, meetings still without a link, only the page text) shows no alert: **Needs you** shows a notice with what changed; press **Dismiss** once you have read it. With the automation off every change shows the alert, which never closes by itself: crawl and prepare by hand, then dismiss it. Details: *After a FIN calendar change* in [season_board.md](season_board.md).

## 5. Review in Data-Fix

**Resume step N** (or **Review results** / **Review structure**) opens the Data-Fix wizard on that source. The five steps are:

1. **Sessions**: meeting, sessions, pools and cities;
2. **Teams**;
3. **Swimmers**;
4. **Events**;
5. **Results**.

Each step lists what it matched in the database and what is new. With the review filter on, you see only what needs a decision; **j** / **k** (or the arrows next to the counter) jump to the next and previous issue. Fix a wrong match, confirm a new team or swimmer, save. What you edit is kept: no automatic build ever overwrites a step you changed.

While a step builds (opening a step not built yet, **Rescan**, **Rebuild**, **Verify all**), a thin progress strip under the top bar shows what it is doing and how far it got. It never blocks the page: it floats over the top of the page without moving it, clicks go through it, it closes by itself when the work ends (or after a minute without news), and its **×** hides it. **Rescan** (in the menu of the active step) asks for a confirmation first.

**Import > Data-Fix sessions** lists every source with a review in progress (highest step, last change), with **Resume** and the purge of its staging rows.

Details: [data_fix/README.md](data_fix/README.md) and [data_fix/PHASES.md](data_fix/PHASES.md).

## 6. Commit summary

**Commit** on the board row (or the link at Step 5) opens the **Commit summary**: what the commit will create and update (meeting, sessions, teams, swimmers, badges, events, results), the new teams and swimmers by name, and a preflight check. Blocking problems are listed and the commit is refused until they are fixed.

**Relays left out.** A crawl may give relays with a team and a time only (FICR, when the site has no relay category yet): they cannot be saved, Step 5 leaves them out and shows **Needs review**. When there is nothing to fix, tick **Commit without the N relays left out of Step 5** on the commit summary (and on **Rehearse commit**): everything else is committed, and the commit report names the relays left out. When the result PDF is published, [re-import the meeting from it](#re-importing-a-meeting-from-its-result-pdf-to-correct-stored-data) to add them: a meeting already committed is not picked up again by itself.

**Relays without swimmers.** A source may also print relays with their category, team and time but no swimmers (some FICR PDFs). Those are saved, without swimmers, and need no confirmation: **Rehearse commit** counts them on a line of their own, for information, and **Data health** lists them as a warning after the commit. Import a source with the members, if one is published, to complete them.

For an authoritative re-import, Step 5 separates **correction** from **purge**. Correction updates an existing result in place (same id, laps kept or realigned) when its category, gender, session or team was wrong, disqualified and no-time rows included; it is non-destructive and normally already on. Stored relays have their own section, **Stored relays to correct**, with the same two switches.

When the re-import puts a swimmer on another team than the badge they already hold this season (e.g. an earlier import matched the team to a wrong one), Step 3 marks the swimmer with a red **TEAM CHANGE** card. If only this meeting's results use the old badge, the default is **Move this badge to the new team**: at commit the badge changes team in place (same id) and its results of this meeting follow it. Otherwise, or if you choose **Create a new badge instead**, a second badge is created and the old one stays (fix it later with **Merge badges** if it was wrong). Save the choice to clear the review; existing results of the same swimmer in the same program are always updated in place, never duplicated, and Step 5 and the commit summary show each team change ("Vita ssd → Ita 12001 ssd"). Purge deletes results (and relays) missing from the new source or provably duplicated; it is off by default, rows missing from the source start as **Keep**, and a deletion acts only when you mark it **Delete** (or accept the default **Delete** of a provable duplicate: same time as the row already bound) and Purge is on. When any such deletion is active, the summary shows a red warning and you must tick its purge acknowledgement (one tick for results and relays together) before pressing **Commit**. **Fix with this** on a candidate row only binds the ids of the stored row (the source's time, rank and DSQ stay) and is refused while a prepare job works on the source. A relay the build could not place (unknown category or gender, an ambiguous match) blocks Step 5 and the commit until it is fixed; Step 5 lists it with what to do.

Press **Commit** once. The commit runs in the background on the local database, in a single transaction: either everything is written or nothing is. If the DB sync check is not green, you are asked to tick a confirmation first (red blocks the commit, see [DB sync](#db-sync-and-the-guided-restore)).

## 7. Commit report

The commit opens its **Commit report**, which updates by itself: **Queued** → **Committing** → **Committed** (or **Failed** / **Refused**, with the reason and the step to review). A committed report shows the statistics, the SQL script it wrote and the season health checks queued after it. **Open the Outbox** leads to the next step; **Back to the Season board** returns to the board.

## 8. Push from the Outbox

Every script that changed the local database waits in **Import > Outbox**, numbered in one global order. The Season board's **Push** button and the commit report open the Outbox on the right script.

1. Press **Push next**, **Push all**, **Push selected** or **Push this script**.
2. Read the confirmation page: the scripts in order, the target API, its environment, a fresh ping and the DB sync verdict. Tick what it asks for (for example the DB sync warning), then confirm.
3. The push runs in the background, one script after the other in order, and stops at the first error.

Details, every state and action: [outbox.md](outbox.md).

## 9. Confirm

- In the Outbox, a pushed script is **sent** ("not verified") until the server reports it: then **applied**, or **failed** with the database error (nothing after it runs on the server until you **Retry**, **Withdraw** or delete it).
- After each push, a DB sync check runs: it should stay green (no **DB sync** pill of its own in the top bar).
- The board row turns **Done** (the meeting has results) or **Structure committed** (a manifest-only meeting: its results come later, see below).

A meeting first committed from its manifest (structure only) is crawled again when FIN publishes the results; it then comes back as **Results ready** and goes through the same routine.

### GoggleCup rankings after new results

A GoggleCup ranking is stored when it is computed: new results never change it by themselves. After each commit, when production applies a commit script, and once a day, admin2 compares the stored rankings of the current championship year with the local results (local DB only, no API call). A cup that changes shows up in the dashboard inbox (**GoggleCup ranking out of date**). On the cup page (Reports > GogglesCup Preview), a banner names the meetings with new results and offers **Recompute ranking**: it computes the ranking again on the server with the same swimmers and the same settings and stores it. The publication doesn't change, and the swimmer selection stays locked. The button is disabled until those meetings are on production (pushed from the Outbox), because the server computes from its own data. **Unlock selection** clears the stored ranking, on the server too, until **Compute** stores a new one. Use it only to change the swimmers.

Every change made on the cup page goes to the server through the API, and the server's answer is written to the local DB at once. A change copied this way shows as **copied locally** in **Remote writes** and does not turn DB sync amber, so a compute, a publish or a save needs no dump and no restore (0.41.0). The call counts as a remote-only write, as before, when:

- the local copy fails (the page says so): **Resync** copies the row again, then **Acknowledge** the call in **Remote writes**;
- the page shows a red warning that local rows changed id, or refuses the copy because a local row holds the same id for another swimmer: both mean a local commit not pushed yet made rows the server also made. The save guard below is there so that this does not happen;
- you restore a dump taken before the call: it then shows as **local copy lost**.

**Save** is off while SQL scripts of the Outbox are not applied on the server yet (0.41.0): a save makes the server create the missing badges of the selected swimmers with its own ids, and those ids could belong to rows your unpushed scripts hold. The page lists the scripts with a link to the Outbox: push them, wait until they show as applied, then save. A script held as "not applied locally" does not count (it changed nothing); discard or apply it when you like. Computing, publishing and the exports work in the meantime.

## Sources

**Import > Sources** shows every file of one season (chosen at the top, remembered), in six tabs:

- **Results**: the sources waiting to be committed, with their FIN id or **non-FIN**, their steps and preparation state, and one button each (open the step, commit summary, **Prepare**). **Prepare** on a non-FIN source (Microplus, FICR, Go&Swim, PDF) runs the same background preparation as the board; the source then shows in **Needs you** like a board meeting.
- **Calendars**: the FIN calendar files; **Select meetings** to crawl some of them, **Crawl all** for the whole file.
- **Manifests**: the manifest PDFs waiting for extraction; **Extract** one or **Extract next 20**.
- **PDFs**: the result PDFs; open one to **Extract** it (the default) and send the result to Data-Fix: see [Result PDFs](#result-pdfs). The old format scan is the collapsed **Legacy scan** card of the same page.
- **Crawler**: start a crawl by hand (FIN calendar, calendar file, FIN meeting, Microplus, FICR, Go&Swim) with the meeting URL; it runs in the background and a notice tells you when it ends. Crawls never run two at a time: yours waits for the board's. A FINA or LEN championship on the new Microplus site (`results.microplustimingservices.com`): **first choose its season at the top of the page**, then paste the address of any swimming page of the meeting and choose the pool length (the site doesn't state it). In a FINA or LEN season the crawl keeps the Italian and San Marino swimmers only; in any other season it keeps every nation. Leave the event filter empty for a crawl to import: with a filter the file holds those events only, under the same name. If a crawl ends with **crawler server stopped responding**, the reason is at the end of `log/crawler.log`. A crawler server keeps the code it loaded when it started: before each crawl the app checks it and, after an update of the crawler code, stops the idle server and starts it again by itself. A crawl that ends with **crawler server runs older code** could not do it (the server is busy, or was started before version 0.20.61): crawl again later, or stop the server in a terminal as the message says (`pkill -f "node server/index.js"`); the next crawl starts it again.
- **Files**: rename, edit or delete any file under the crawler data folder (a JSON is checked before saving; backups and archives are read-only). **Archive** moves a file you have already processed (or a copy left behind when FIN renamed a meeting) to its `.done` folder, together with the files that belong to it: a Data-Fix source with its whole set (working copy, steps, backups, logs: staged rows are dropped and the board forgets it), a manifest with its `.txt`, a result PDF with its `.txt` and `.log`, a calendar CSV. In a `.done` folder **Move back** brings it back: always for a manifest, a result PDF or a calendar file, for a Data-Fix source only if you archived its every file with the button and it was not committed since (one archived by a commit stays). The confirmation lists every file that moves; a click is refused, with the reason, while something works on the file (commit, preparation, crawl of the meeting, scan, extraction, clean-up). Archiving a source in review also lifts its protection: the later tidy-ups of that meeting go ahead.

**Redundant files.** A calendar CSV crawl also re-crawls the meetings already committed: their result-free crawl files show as **redundant file** / **PDF pending** on the board. After each crawl the files that very crawl wrote are tidied by themselves (same rule as the board crawls; never a meeting with work in progress, a lease or your edits), and old calendar files move to `calendar.done`. For what is already on disk, **Sources › Results › Clean up redundant files (N)** (or the link in the board header) lists what would move, where and why, and what stays and why; **Move N files** applies exactly that list. It also takes the manifests identical to one already archived under another name (FIN renamed the meeting), the logs and backup copies a commit left in `results.new`, the result PDFs whose extraction was committed from that same file (to `pdfs.done`; a PDF republished with other content stays listed) and the copies of an archived PDF. A meeting you edited, or in review, is protected until its commit only (or until you archive it): after that its leftovers are tidied like any other. Nothing is deleted: result files go to `results.backup/<season>/cleanup-<time>/`, manifests to `manifests.done`, calendar files to `calendar.done`, leftovers of a commit next to their meeting in `results.done`, committed result PDFs to `pdfs.done`, and every move is written at once to the `MOVES.txt` of that folder. To undo, move them back as `MOVES.txt` lists them. On the Manifests tab, a PDF of a meeting already linked shows **meeting linked** and **Extract next** skips it. Details: the *Redundant files and the clean-up* section of [season_board.md](season_board.md).

### Result PDFs

A meeting that publishes its results only as a PDF is read from the PDF itself: it is the source of truth when it and a crawled file disagree.

1. **Sources › PDFs**, open the PDF (the season is the one chosen at the top), press **Extract**. It runs in the background on the pipeline worker (a queued commit goes first) and writes `results.new/<season>/<name>-lt4.json`; nothing is committed. Extracting again replaces that file only when you confirm, and keeps the old one as `.orig`.
2. Read the **report card** before going on: **errors** (a value not found on the page, a result with no time and no status, records that do not match the page), the share of **words read** (overall and on the worst page: under 98% something of the layout is missed), and the **flags by type** with the first flagged rows (page, event, name). A lap that does not add up is often an error printed in the PDF itself: it stays as printed. A **same swim read twice** error means the PDF holds a page layout the profile does not know (a points table or a team ranking read as results): don't prepare that source, the profile needs fixing first. The FICR "Punteggio Master" and "Classifica per Società" tables are skipped since 0.20.13, the FIN "Classifica società" and "Classifica punti FINA" since 0.20.19.
3. **Open in Data-Fix** and go through the steps as for any source. What is different for a PDF:
   - **Step 3, genders**: when the PDF prints no gender for a swimmer (mixed events, some layouts), the swimmer comes with no gender: it is matched in the DB or you choose it. Swimmers left unresolved block Step 3 and Step 5. A gender, or a year of birth that changes the category, set after Step 5 was built makes Step 5 stale: it rebuilds itself when you open it, and the swimmer's results move to the program of that gender (when Step 5 holds your edits, press **Rebuild** on its banner).
   - **Ranks**: one rule for every source: disqualified, out-of-race and timeless rows have rank 0, the others are ranked by time and equal times share a rank (1, 1, 3). When the PDF prints heat positions or positions across the whole event, Step 5 computes the ranks within category and gender. For any program, whatever the source, Step 5 checks the printed ranks against the times and recomputes them when they disagree: an info line for a crawled file, a review item for a PDF (a rank contradicting the times often means a misread row). When the DB program holds valid results the source does not carry, the printed ranks are kept and the card says "ranks not checked". The program cards show printed -> computed and list the rank-0 rows last. **FINA and LEN meetings** (0.20.43) are the exception: only the Italian swimmers are imported, so their printed ranks are the official places among every nation and have gaps on purpose. Step 5 never recomputes them (nor computes heat positions): a yellow alert at the top of the page says the ranks are kept as printed, the cards with gaps say "Printed ranks kept (FINA/LEN)", and Data health lists those gaps as info, "kept as they are". If re-ranking is really required, the only way is **Operations > Recompute ranks** after the commit (or `bin/rails recompute:ranks`), which asks you to type `RERANK FINA <id>` / `RERANK LEN <id>`.
   - **Disqualifications and no-shows**: the printed reason is kept as the DSQ note of the result. A result is flagged disqualified only when the source says so (SQ, DSQ, a DSQ reason) or the swimmer retired (RT, Ritirato): a retired swimmer is stored as disqualified with the code "Non ha terminato la gara" (GK) and the printed marker as the note. A swimmer or relay that did not start (NP, Assente) or was not classified (NC) is stored with no time, rank 0 and **not** disqualified, with the printed marker as its note; Step 5 shows the marker (grey badge) instead of a DSQ badge, and a re-import corrects a no-show stored as disqualified in place. A PDF extracted before this rule carries no marker: extract it again before preparing it. Relay swimmers and their legs are staged too. A PDF extracted before version 0.20.0 does not record these markers: the commit refuses it ("Result PDF extracted by an older version"). Step 5 and the commit summary then show **Extract the PDF again** (with **PDF page**, where the extraction card follows the job); the PDF page itself says that its Data-Fix source is outdated and its **Extract again** button replaces it (the old file is kept as `-lt4.orig.json`). Then prepare the source again (**Prepare** on the board, or open the steps).
4. Commit and push as usual ([Commit summary](#6-commit-summary), [Outbox](#8-push-from-the-outbox)).

**"No layout profile matches"**: the card says so, the PDF shows **needs a profile** in the list, and **Needs you** lists it under *PDFs needing a profile*. Press **Draft a profile** (choose an engine, or none for the deterministic draft only). On the **Profile review** page read the trial, edit the YAML if needed, **Try**, then **Save profile**, and **Extract** the PDF again. The saved profile is a file of the application (`app/strategies/pdf_results/profiles/`): commit it with git (see [result_extraction.md](pdf_processing/result_extraction.md), *How to add a layout*). Layouts without a profile yet include the Go&Swim PDFs (De Akker, Coopernuoto): the legacy scan still reads some of them.

**The wrong layout is recognised, or none.** The profile is recognised from the pages; the **Layout profile** menu above the **Extract** button of the PDF page (0.20.57) forces one of the known ones instead. Use it when the report names the wrong profile, or when no profile matches a PDF that looks like a known layout. The choice reads every page with that profile and is remembered for this PDF (badge **profile chosen by hand** on the report card), also by **Extract again and rebuild** and by the automatic extractions, until you choose **Automatic** again. Many errors with the *right* profile are not solved here: the layout has a variant the profile does not know yet, and the profile needs fixing.

**After a layout profile fix.** When a profile is fixed (its version raised, e.g. `fin` v2 → v3), every source it extracted with the older version and not yet committed shows, on each Data-Fix step and on the PDF page, **Extracted with an older version of its layout profile** with **Extract again with v3 and rebuild**. One click extracts the PDF again (the old file is kept as `.orig`) and then discards only the steps whose data changed, with the steps built on them, and prepares the source again: the other steps keep your edits. The confirmation lists the steps with edits that may be discarded. With **Automatic result-PDF extraction** on, a source whose steps hold no edits is extracted again and rebuilt by itself; one with edits waits for your click (the automation never discards an edit). **Needs you** lists every such source under *PDFs to extract again* until it is extracted again: an item to act on when it waits for you, a notice when the automation should take it. A committed meeting is never touched (re-importing it is the routine below).

**Automatic mode (optional, off by default).** The switch **Automatic result-PDF extraction** (dashboard system column and the board header) lets the planner extract by itself the result PDFs of the board season whose meeting has no other results (none crawled, none in the DB) and is not under review, never a PDF no profile reads, at most 2 at a time, once per file. The new file is then prepared like any results (Auto-prepare); commit and push stay yours. A failed automatic extraction shows in **Needs you** with **Open the PDF**. The switch is off with the master switch, without the ops DB and with `ADMIN2_AUTOMATION=0`. Details: *Pipeline automation* in [season_board.md](season_board.md).

**Duplicate PDFs.** FIN names the same meeting differently from one crawl to the next, so one PDF could appear under two names. The crawler now keeps one copy (`pdfs/<season>/downloads.json`), and **Clean up redundant files** lists an existing copy as *result PDF identical to another one*: the copy with a scan or a result file is kept, the others move with their `.txt` and `.log`. A PDF you archived to `pdfs.done` is not downloaded again by a later crawl, under any name, unless FIN publishes it with other content. To extract an archived PDF again (e.g. for a correction), **Move back** it first: the extraction reads the season from `pdfs/<season>`.

**Check an imported meeting against its PDF.** `bin/rails pdf_results:compare_db pdf=<PDF> meeting_id=<id>` prints a read-only report of what the PDF prints and the DB holds differently (category, rank, time, DSQ, laps, relays, rows on one side only). It writes nothing; correcting a meeting from it is the routine below.

### Re-importing a meeting from its result PDF to correct stored data

Use it when `pdf_results:compare_db` (below) shows a meeting stored with wrong categories, genders, ranks or relays. One re-import at a time: sources prepared together collide when a swimmer has the same event, category and team in two meetings.

1. Extract the PDF: **Sources › PDFs › Extract** (confirm the replacement), or `bin/rails pdf_results:extract pdf=<path> force=1`.
2. **Prepare** the source (board or Sources) and open it in Data-Fix.
3. **Step 3**: swimmers the meeting already has are bound by year of birth and name, also when the PDF cuts the name (pill **Name cut in source**); several candidates or a gender conflict stay for you. Check the new swimmers. A swimmer printed with the team name cut two ways (relay rows and individual rows) has two cards; when both team spellings are bound to the same team in Step 2, the second card says **Same swimmer as another key** and the commit creates one swimmer for both.
4. **Step 5**: read the ranks note (recomputed, "ranks not checked", "kept" on a FINA/LEN meeting); **results to correct** (each stored result that moves, with its reason: category, gender, session, outcome, team; default **Correct in place**); **relays the build could not place**; **Stored relays to correct** (Move and update / Keep / Delete). Deletions need Purge on.
5. **Commit summary**: read the **correction gate** card (a failed gate needs its own confirmation: read the failed checks first; the same check is `bin/rails pdf_results:gate lt4=<lt4.json> meeting_id=<id>`), press **Rehearse commit** (the whole commit in a transaction that is rolled back: check the counts and the SQL), tick the purge acknowledgement if any deletion is active, then **Commit**.
6. **Push** from the Outbox ([section 8](#8-push-from-the-outbox)).
7. Run `bin/rails pdf_results:compare_db` again and look at **Data health** for the meeting: the results checks (cross-program duplicates, relays without swimmers, empty programs, ranks) should be clean. Empty programs left by older imports go with **Delete the empty programs** (a finding's Fix button for its meeting, the button at the top of the check's page for the whole season, or **Operations > Delete empty programs**, whose form already lists every season that has some), then push the script.

Details: the *Sources* section of [season_board.md](season_board.md), [crawler/crawler_interaction.md](crawler/crawler_interaction.md), [pdf_processing/manifest_extraction.md](pdf_processing/manifest_extraction.md), [pdf_processing/result_extraction.md](pdf_processing/result_extraction.md) and [pdf_processing/pdf_processing.md](pdf_processing/pdf_processing.md).

## Data health and operations

**Data quality > Data health** checks every season on the local database (duplicate badges, meetings without results, possible duplicate swimmers, results without swimmer, ...). One cell per season and group opens its findings; you can **Acknowledge** a finding, **Ignore** it with a note, or fix it.

**Fix** opens the matching operation (**Data quality > Operations**) with its form already filled:

1. **Dry run**: shows what would change (console output, summary, warnings, the SQL); nothing is written.
2. **Apply locally and add to Outbox**: after the confirmation the dry run asks for (a tick, or a typed text such as `MERGE 12 INTO 34` for merges), the SQL runs on the local database, then its script joins the Outbox.
3. Push it from the Outbox like a commit script.

The finding turns resolved at the next check once the problem is gone. **Operations** also lists every run (with its live progress and console) and the read-only checks.

**Stored no-shows.** Older imports stored a swimmer or relay that did not start (NP, Assente, ASS, Non part, DNS) as disqualified. Once per season that has them, open **Operations > Unflag stored no-shows**, give the season (or one meeting), read the dry run (counts per meeting and per note, and what stays flagged), apply, then push the script; run **Recompute ranks** for the same season if the dry run suggests it.

Details: the *Data health* section of [season_board.md](season_board.md).

## Season-start checklist

At the start of each championship season (usually September/October), open **Data quality > Operations > Season-start checklist** and pick the new season. Eight steps, each opening only when the previous ones are done: season rows, categories, migrated databases, standard-timings file, standard-timings import, remote season, static calendar URLs, Season board backfill.

Details: [HOWTO_prepare_new_season_at_championship_start.md](HOWTO_prepare_new_season_at_championship_start.md).

## DB sync and the guided restore

**Data quality > DB sync** answers one question: does the local database still mirror production? Its verdict (in the top bar a green one is part of the **All OK** pill; amber or red shows a **DB sync** pill):

- **green**: fine;
- **amber**: something to read (for example remote edits made from admin2: **Acknowledge** them once checked);
- **red**: the next commit could collide with production data, or a script failed on the server: commits and operations are blocked;
- **unknown**: no comparison (API unreachable, sign in again).

**Check now** runs a fresh check. When the verdict is red because production moved on, the fix is a fresh copy of the production database: **Restore local DB...** opens the guided restore. It replaces the local database with a production dump already on your computer, keeps your sign-in, the Outbox history and the crawler files, and refuses to start while scripts are still waiting to be pushed. Every page says "Local DB restore in progress" while it runs.

The usual way, from a terminal in goggles_admin2: `bin/rails db_restore:rebuild`. One command fetches a fresh dump from production (the two `cap` commands), names it after the last script pushed (`production-NNNN-backup.sql.bz2`), asks once, loads it and runs the restore's clean-up: your sign-in is kept and the remote edits older than the dump are acknowledged, so DB sync turns green by itself. Use the wizard to pick a dump by hand, or `bin/rails db_restore:rebuild from=<dump>`.

Or all from the DB sync page: **Fetch production dump** creates and downloads a fresh dump in the background, whatever the verdict (a few minutes; the local database is not touched). A card follows it; when it is done, **Restore from this dump** opens the guided restore on that dump, with its usual checks and confirmation. If the fetch fails, the card shows cap's last lines: usually the web server could not use your SSH key (start it from a terminal where `cap` works), and the terminal command does the same job. When the verdict is amber because of remote edits, a line under the reasons says the same: fetch and restore, or **Acknowledge** them if you don't need them locally.

The top-bar pills follow a finished check (DB sync **Check now**, FIN page check, a dump fetch) within a second, without reloading the page.

Details: [db_sync.md](db_sync.md) and [db_restore.md](db_restore.md).

## Finding things

Press **Ctrl+K** (Cmd+K on a Mac), or the search button of the top bar, and type: it finds any page of the sidebar and, from two letters, meetings, teams, swimmers and Data-Fix sessions of the local database. Arrows to move, Enter to open, Esc to close.

The entity pages (**Entities**, **Support**) list the production data through the API, with filters and links to related pages; an API error shows on the page with a **Retry** button.

## Kill switches

Every switch is flipped in place (the page stays where it is) and logged in **Activity**.

- **Automation** (master switch), **Auto-extract manifests**, **Auto-prepare** and **Auto-crawl the FIN 'Eventi' calendar**: in the dashboard **System status** zone and on the Season board header. Off = nothing is crawled, extracted or prepared by itself (and the FIN alert never closes by itself); every button keeps working. **Needs you** shows **Automation paused** while the master switch is off. The calendar switch alone stops only the automatic "Eventi" calendar crawl (after a FIN change and the daily one).
- `ADMIN2_AUTOMATION=0` in the server environment forces all four off without touching the stored switches (restart the server to apply or remove it); the switches then show off and cannot be flipped.
- **Auto-prepare** on a board row: off stops the automatic preparation of that meeting only.
- **Operations** (dashboard **System status** zone and the **Operations** page header): off hides the **Fix** buttons and refuses the applies; turn it back on from the same places.

Every toggle is logged in **Activity**.

## After updating admin2

After pulling a new version (read its `CHANGELOG.md` entry first: it lists the steps a version needs):

1. `bin/rails ops:prepare`: creates or migrates the local ops database (with a backup before any migration) and prunes old events and web sessions. Always safe to run.
2. Restart the server (and the `bin/jobs` workers when you run them in their own process): new jobs and queues are only picked up after a restart.
3. Sign in again if you are asked to. After the update that moved the web sessions to the ops database (0.10.91) everybody signs in once more.

The old `/pull/...` and `/pdf/extract_txt` addresses still open the matching **Sources** tab for this release; update your bookmarks.
