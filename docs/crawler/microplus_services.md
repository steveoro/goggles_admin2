---
description: Files, fields and rules of the Microplus results app crawler (microplustimingservices.com)
---

# Microplus results app (`*.microplustimingservices.com`)

Written for the European Masters 2026 (Šamorín, season 253, admin2 0.20.59). Crawler: `crawler/server/microplus-services-crawler.js`; parameters and output file: `crawler/README.md`.

## Files of a meeting site

Base: `https://results.microplustimingservices.com/<Meeting>`. Everything is a static JSON file, without a login.

| File | Content |
|---|---|
| `assets/api_config.json` | `EXPORT.ROOTEXPORTLIVE`: the data folder (refused when it is not on `*.microplustimingservices.com`) |
| `assets/sports_config.json` | `Venues[]`: pool (`descr`) and city (`descr2`) of each sport; optional |
| `<data>/NU/contatori.JSON` | list of the files; `cod` `SCH_D` = one programme per day |
| `<data>/NU/ScheduleByDate_<n>.JSON` | `gi` day (dd/mm/yyyy), `e[]` events: `c0`-`c3` codes, `d_it` / `d_en` titles, `tab[]` published pages |
| `<data>/NU/NU<c0><c1>RIEP<c2, last two digits> <c3>.JSON` | results of a whole event, by category (`RIEP` in `tab[].nf`) |

`NU` is swimming (sport `1` in the page addresses): the pages of the other sports are refused. A few files are not valid UTF-8 and are read as windows-1252. Texts hold HTML entities (`ACQUARE&#39;`, `SWIM&amp;CARE`).

A missing event file fails the whole crawl, so that no result is dropped silently. An event without a published summary is skipped with a warning.

## A result row

| Field | Meaning |
|---|---|
| `PlaCls` | official place in the category, among every nation, or a marker: `NT`, `DNS`, `DSQ`, `ABS` |
| `PlaNat`, `PlaTeamCod`, `TeamDescrIta` | nation **of the club**, club code (starts with the nation), club name |
| `PlaSurname`, `PlaName`, `PlaBirth`, `PlaCod` | swimmer (complete name cut at 24 characters), birth year, site's code |
| `PlaCat` | `50-54`; relays `120-159` or `80+` |
| `MemPrest`, `MemRComment` | final time or marker; reason of a disqualification |
| `MemRBatt`, `PlaLane`, `MemRBattCls` | heat, lane, place in the heat |
| `MemFields[].V` | values of the columns named by `ExtraDetails.Eng[].Field`: `R.T.`, `50m`, `100m`, ..., `FINISH` |
| `Players[]` | relay swimmers: same name fields, `PlaPrest` = leg time |

## Rules

- **Nations**: with `nations`, only the rows of those nations are kept; a blank nation is read from the club code. Rails asks for `ITA,SMR` (`Recompute::International::NATIONS`) in a FINA or LEN season. Since the nation is the club's, an Italian swimming for a foreign club is left out and a foreigner of an Italian club is kept.
- **Places** are the official ones and are never renumbered in a FINA or LEN season.
- **`NT`** ("No Mark"): swum to the end, but slower than the time limit. The site prints no time; the last split is the time swum. It is kept with its laps, `status: 'NT'` and `out_of_race: true`, so Data-Fix stores it with rank 0 and the note "NT", not disqualified (operator's decision of 2026-12-24).
- **`DNS`**: no time, not disqualified. **`DSQ`**: disqualified, with the reason, without time and laps. Any other marker is passed on in `status` with a warning.
- **Categories** become the season's codes: `50-54` is `M50`, 100 years or more `MA0`, `80+` is `80-99`. On this site `80+` means a team with a swimmer under 25, so its ages can add up to more than 99: Step 5 notes it and keeps the printed category.
- **Days**: one `manifestSessions` entry per day and `sessionOrder` / `eventOrder` on each event. An event swum over two days has one file and belongs to its first day.
- **Pool length**: not on the site, so the form asks for it. Data-Fix takes a blank one for a 25 m pool.
- **Relay genders**: by the site's swimmer code, from the individual events and the men's and women's relays of every nation; then, in a mixed relay, the swimmers left are of the other gender once two of one are known. A gender nothing tells stays blank, with a warning.
- **Laps**: every 50 m, the final time excluded; a missing split is left out.

## Check against the result PDFs

Measured on 2026-12-24 on the live site against the seven daily PDFs (`crawler/data/pdfs/len/MasterSamorin2026.full`): 6813 rows read, 541 kept (520 individual, 21 relays), all found in the PDFs with the same name, event, place and time or marker, and none missing. The PDFs have no birth years for the relay swimmers and print only the 100 m splits of the 800 m, so the crawl is the better source.
