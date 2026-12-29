/*
 * Microplus swimming results crawler, new app (results.microplustimingservices.com/<Meeting>).
 *
 * The site is an Angular page over static JSON files: this crawler reads the programme of each day and one summary
 * file per event, and writes one layoutType 4 file. The old PHP pages (*.microplustiming.com) are read by
 * microplus-crawler.js. Site files and rules: docs/crawler/microplus_services.md
 */
const fs = require('fs');
const path = require('path');
const CrawlUtil = require('./utility');
const MicroplusServicesApiClient = require('./microplus-services-api-client');
const { clean, nullable } = require('./ficr-crawler-utils');
const {
  FINISH_LABEL,
  NAME_LIMIT,
  REACTION_LABEL,
  buildLaps,
  cleanText,
  convertTiming,
  eventDefinition,
  increasing,
  individualCategory,
  labelledSplits,
  normalizeName,
  parseMeetingUrl,
  relayCategoryCode
} = require('./microplus-services-utils');

const DISQUALIFIED = 'DSQ';
const BEYOND_TIME_LIMIT = 'NT'; // ("No Mark": swum to the end, slower than the time limit)
const KNOWN_MARKERS = [DISQUALIFIED, BEYOND_TIME_LIMIT, 'DNS'];
const SUMMARY = 'RIEP';

class MicroplusServicesCrawler {
  // Options: `nations` ("ITA,SMR": only their rows; blank = every row), `poolLength` ("25" / "50": the site has none),
  // `targetEventTitle` (only the events whose title contains it).
  constructor(seasonId, meetingUrl, options = {}) {
    this.seasonId = seasonId;
    this.meetingUrl = meetingUrl;
    this.layoutType = 4;
    this.nations = clean(options.nations).toUpperCase().split(',').map(clean).filter(Boolean);
    this.poolLength = clean(options.poolLength);
    this.targetEventTitle = clean(options.targetEventTitle);
    this.clientOptions = {
      fetchImpl: options.fetchImpl, maxRetries: options.maxRetries, requestDelayMs: options.requestDelayMs
    };
    this.resetCrawlState();
  }

  async run() {
    try {
      CrawlUtil.updateStatus(`[microplus-services-crawler] Starting crawl for season ${this.seasonId}...`);
      const output = await this.crawlFromApi({
        onProgress: (detail, current, total) => CrawlUtil.updateStatus(detail, 'OK, running', current, total)
      });
      const outputPath = this.writeOutput(output);
      CrawlUtil.updateStatus(`Saved "${path.basename(outputPath)}"`, 'OK, done, idle');
      return output;
    } catch (error) {
      CrawlUtil.updateStatus(`Microplus crawl failed: ${error.message}`, 'ERROR');
      throw error;
    }
  }

  resetCrawlState() {
    this.warnings = [];
    this.genders = new Map(); // site's swimmer code → M / F (null = both found)
    this.rowsRead = 0;
    this.rowsKept = 0;
  }

  // Crawls the whole meeting and returns the LT4 output (writes nothing).
  async crawlFromApi({ onProgress = () => {} } = {}) {
    this.resetCrawlState();
    this.apiClient = new MicroplusServicesApiClient(parseMeetingUrl(this.meetingUrl), this.clientOptions);
    await this.apiClient.open();
    const days = this.meetingDays(await this.apiClient.loadSchedules());
    const events = this.meetingEvents(days);
    for (const [index, event] of events.entries()) {
      onProgress(`Microplus event ${event.title}`, index + 1, events.length);
      event.summary = await this.loadSummary(event);
    }
    this.indexGenders(events);

    const output = this.createOutput(days, events, await this.apiClient.loadVenues());
    events.forEach((event) => this.addEvent(output, event));
    if (!output.events.length) {
      const nations = this.nations.length ? ` for ${this.nations.join(', ')}` : '';
      throw new Error(`No results${nations} in ${events.length} events (${this.rowsRead} rows read)`);
    }
    output._meta = { crawl: { nations: this.nations, rows_read: this.rowsRead, rows_kept: this.rowsKept } };
    if (this.warnings.length) output.crawlerWarnings = this.warnings;
    return output;
  }

  // The days with a programme, by date: { date, order, events }.
  meetingDays(schedules) {
    return schedules
      .map((schedule) => ({ date: this.isoDate(schedule.gi), events: schedule.e || [] }))
      .filter((day) => day.date && day.events.length)
      .sort((a, b) => a.date.localeCompare(b.date))
      .map((day, index) => ({ ...day, order: index + 1 }));
  }

  // The events with published results; one spread over two days has a single file and belongs to its first day.
  meetingEvents(days) {
    const events = new Map();
    days.forEach((day) => day.events.forEach((row) => {
      const key = [row.c0, row.c1, row.c2, row.c3].join('|');
      const published = (row.tab || []).some((tab) => tab.nf === SUMMARY);
      const known = events.get(key);
      if (known) known.published = known.published || published;
      else events.set(key, { row, title: cleanText(row.d_it), titles: [row.d_it, row.d_en], day, published });
    }));
    const wanted = [...events.values()].filter((event) => this.matchesTarget(event));
    if (!wanted.length) throw new Error(this.targetEventTitle ? `No event matches "${this.targetEventTitle}"` : 'No events in the programme');
    wanted.filter((event) => !event.published).forEach((event) => this.warn(`No results published for "${event.title}": skipped`));
    return wanted.filter((event) => event.published);
  }

  // Spaces and case don't count: "50 m freestyle" matches "50m Freestyle Women" (the old Microplus pages print "50 m").
  matchesTarget({ titles }) {
    const compact = (text) => cleanText(text).replace(/\s+/g, '').toUpperCase();
    const target = compact(this.targetEventTitle);
    return !target || titles.some((title) => compact(title).includes(target));
  }

  // A missing file would silently drop the results of an event: a failure here stays fatal.
  async loadSummary({ row, title }) {
    try {
      return await this.apiClient.loadSummary(row);
    } catch (error) {
      throw new Error(`Results of "${title}" could not be loaded: ${error.message}`);
    }
  }

  // The relays print no gender: from the individual and the men's / women's relay events (every nation's rows), then
  // in a mixed relay the swimmers left are of the other gender once two of one are known.
  indexGenders(events) {
    const mixed = [];
    events.forEach((event) => {
      event.definition = eventDefinition(event.summary.Competition?.Ita || event.title);
      const { eventGender } = event.definition;
      (event.summary.data || []).forEach((row) => {
        const codes = (row.Players?.length ? row.Players : [row]).map((player) => clean(player.PlaCod)).filter(Boolean);
        if (eventGender === 'X') mixed.push(codes);
        else codes.forEach((code) => this.storeGender(code, eventGender));
      });
    });

    let changed = true;
    while (changed) {
      changed = false;
      mixed.filter((codes) => codes.length === 4).forEach((codes) => {
        ['F', 'M'].forEach((gender) => {
          const unknown = codes.filter((code) => !this.genders.has(code));
          if (!unknown.length || codes.filter((code) => this.genders.get(code) === gender).length !== 2) return;
          unknown.forEach((code) => this.genders.set(code, gender === 'F' ? 'M' : 'F'));
          changed = true;
        });
      });
    }
  }

  storeGender(code, gender) {
    this.genders.set(code, this.genders.has(code) && this.genders.get(code) !== gender ? null : gender);
  }

  createOutput(days, events, venues) {
    const venue = venues.find((item) => clean(item.sport).toUpperCase() === 'SWIMMING') || {};
    const summary = events[0]?.summary || {};
    const meetingName = cleanText(summary.Export?.ExpName);
    const cityName = cleanText(venue.descr2);
    return {
      title: meetingName,
      dates: days.map((day) => day.date).join(','),
      place: cityName || cleanText(summary.Event?.Place).split(' / ')[0],
      cityName,
      venueName: clean(cleanText(venue.descr).replace(/[®™]/g, '')),
      poolLength: this.poolLength,
      meetingName,
      competitionType: 'Master',
      layoutType: this.layoutType,
      seasonId: this.seasonId,
      meetingURL: this.meetingUrl,
      manifestSessions: days.map((day) => ({ session_order: day.order, date: day.date })),
      swimmers: {},
      teams: {},
      events: []
    };
  }

  addEvent(output, { definition, day, summary }) {
    const { legLength, legCount, ...fields } = definition;
    const labels = (summary.ExtraDetails?.Eng || []).map((item) => item.Field);
    const rows = summary.data || [];
    const kept = rows.filter((row) => this.wantedNation(row));
    this.rowsRead += rows.length;
    this.rowsKept += kept.length;
    if (!kept.length) return;

    output.events.push({
      ...fields,
      sessionOrder: day.order,
      eventOrder: output.events.filter((event) => event.sessionOrder === day.order).length + 1,
      results: kept.map((row) => (definition.relay
        ? this.relayResult(output, definition, row, labels)
        : this.individualResult(output, definition, row, labels)))
    });
  }

  wantedNation(row) {
    return !this.nations.length || this.nations.includes(this.nationOf(row));
  }

  // The nation is the club's: blank on a few rows, whose club code starts with it ("ITA019").
  nationOf(row) {
    return (clean(row.PlaNat) || clean(row.PlaTeamCod).slice(0, 3)).toUpperCase();
  }

  individualResult(output, definition, row, labels) {
    const name = this.swimmerName(row);
    const label = `${name.completeName} (${definition.eventCode} ${definition.eventGender} ${clean(row.PlaCat)})`;
    const splits = labelledSplits(row, labels);
    const common = this.commonFields(output, row, splits, label);
    let laps = common.timing ? buildLaps(splits) : [];
    if (laps.length && !increasing([...laps.map((lap) => lap.timing), common.timing])) {
      this.warn(`Split times out of order, no laps kept: ${label}`);
      laps = [];
    }
    return {
      ...common,
      swimmer: this.addSwimmer(output, { ...name, gender: definition.eventGender, player: row, team: common.team }),
      category: individualCategory(row.PlaCat),
      gender: definition.eventGender,
      reaction_time: nullable(splits.get(REACTION_LABEL)),
      laps
    };
  }

  relayResult(output, definition, row, labels) {
    const name = cleanText(row.PlaNameL);
    const label = `${name} (${definition.eventCode} ${definition.eventGender} ${clean(row.PlaCat)})`;
    const common = this.commonFields(output, row, labelledSplits(row, labels), label);
    const players = row.Players || [];
    const { legCount, legLength } = definition;
    if (players.length !== legCount) this.warn(`${players.length} swimmers listed for ${legCount} legs, not kept: ${label}`);
    return {
      relay: true,
      ...common,
      relay_name: name || common.team,
      category: relayCategoryCode(row.PlaCat),
      gender: definition.eventGender,
      laps: players.length !== legCount ? [] : players.map((player, index) => ({
        distance: `${legLength * (index + 1)}m`,
        delta: (common.timing && convertTiming(player.PlaPrest)) || '', // (blank: the leg keeps its swimmer only)
        swimmer: this.relaySwimmer(output, definition, player, common.team, label)
      }))
    };
  }

  // The fields shared by the individual and the relay rows, the outcome first: a place and a time; NT keeps the time
  // swum (last split), out of the ranking; DSQ has the reason and no time; any other marker is passed on.
  commonFields(output, row, splits, label) {
    const place = clean(row.PlaCls).toUpperCase();
    const ranking = /^\d+$/.test(place) && Number(place) > 0 ? Number(place) : null;
    const marker = ranking ? null : place;
    const disqualified = marker === DISQUALIFIED;
    const swum = convertTiming(row.MemPrest) || (marker === BEYOND_TIME_LIMIT ? convertTiming(splits.get(FINISH_LABEL)) : null);
    const timing = disqualified ? null : swum;
    if (marker !== null && !KNOWN_MARKERS.includes(marker)) this.warn(`Unknown marker "${marker}", kept as it is: ${label}`);
    else if (!timing && (ranking || marker === BEYOND_TIME_LIMIT)) this.warn(`No time found for "${place}": ${label}`);
    return {
      ranking: timing ? ranking : null,
      team: this.addTeam(output, row.TeamDescrIta),
      timing,
      heat: this.integerOrNull(row.MemRBatt),
      heat_position: this.integerOrNull(row.MemRBattCls),
      lane: this.integerOrNull(row.PlaLane),
      nation: this.nationOf(row),
      disqualified,
      ...(disqualified && cleanText(row.MemRComment) ? { disqualification_notes: cleanText(row.MemRComment) } : {}),
      ...(marker && !disqualified ? { status: marker } : {}),
      ...(marker && timing ? { out_of_race: true } : {}),
      source_category: nullable(clean(row.PlaCat)),
      source_athlete_id: nullable(clean(row.PlaCod))
    };
  }

  relaySwimmer(output, { eventGender }, player, team, label) {
    const name = this.swimmerName(player);
    const gender = eventGender === 'X' ? this.genders.get(clean(player.PlaCod)) || null : eventGender;
    const key = CrawlUtil.createSwimmerKey(gender, name.lastName, name.firstName, clean(player.PlaBirth), team);
    if (!gender && !output.swimmers[key]) this.warn(`Gender not known: ${name.completeName}, ${label}`);
    return this.addSwimmer(output, { ...name, gender, player, team });
  }

  swimmerName(player) {
    const lastName = normalizeName(player.PlaSurname);
    const firstName = normalizeName(player.PlaName);
    return { lastName, firstName, completeName: clean(`${lastName} ${firstName}`) };
  }

  addTeam(output, value) {
    const name = cleanText(value);
    if (!name) return '';
    const key = CrawlUtil.createTeamKey(name);
    if (!output.teams[key]) output.teams[key] = { name };
    return key;
  }

  addSwimmer(output, { gender, lastName, firstName, completeName, player, team }) {
    const year = this.integerOrNull(player.PlaBirth);
    const key = CrawlUtil.createSwimmerKey(gender, lastName, firstName, year, team);
    if (output.swimmers[key]) return key;

    if (completeName.length >= NAME_LIMIT) this.warn(`Name possibly cut by the site (${NAME_LIMIT} characters): ${completeName}, ${team}`);
    output.swimmers[key] = {
      lastName, firstName, complete_name: completeName, gender, year, team, source_athlete_id: nullable(clean(player.PlaCod))
    };
    return key;
  }

  // "3." → 3; null for a blank.
  integerOrNull(value) {
    const number = parseInt(clean(value), 10);
    return Number.isNaN(number) ? null : number;
  }

  // "20/08/2026" → "2026-08-20"
  isoDate(value) {
    const match = clean(value).match(/^(\d{2})\/(\d{2})\/(\d{4})$/);
    return match ? `${match[3]}-${match[2]}-${match[1]}` : null;
  }

  outputFilename(output) {
    const date = CrawlUtil.parseFirstMeetingDate(output.dates) || 'xxxx-xx-xx';
    const name = CrawlUtil.sanitizeForFilename(output.meetingName || 'microplus-results');
    return `${date}-${name}-lt${this.layoutType}.json`;
  }

  writeOutput(output) {
    const folder = CrawlUtil.assertDestFolder('data/results.new', this.seasonId);
    const outputPath = path.join(folder, this.outputFilename(output));
    fs.writeFileSync(outputPath, JSON.stringify(CrawlUtil.withFinEventLink(output, null, outputPath), null, 2), 'utf8');
    return outputPath;
  }

  warn(message) {
    this.warnings.push(message);
    console.warn(`[microplus-services-crawler] ${message}`);
  }
}

module.exports = MicroplusServicesCrawler;
