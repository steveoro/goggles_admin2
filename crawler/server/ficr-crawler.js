/*
 * FICR swimming results crawler.
 *
 * FICR's Angular application is backed by a JSON API. This crawler uses that
 * API as the primary source and keeps browser acquisition as a fallback for
 * source variants that cannot be reached directly.
 */
const fs = require('fs');
const path = require('path');
const fetch = require('node-fetch');
const puppeteer = require('puppeteer');
const CrawlUtil = require('./utility');
const FicrApiClient = require('./ficr-api-client');
const FicrUtil = require('./ficr-crawler-utils');
const {
  clean,
  cleanNullable,
  decodeSegment,
  deltaTiming,
  fixMojibake,
  groupHistory,
  normalizeEventCode,
  normalizeGender,
  normalizeMeetingName,
  nullable,
  parseHeaderDates,
  positiveOrNull,
  relayDistance,
  strokeCode
} = FicrUtil;

// The rows of a result answer (an empty list when it has none).
function rowsOf(payload) {
  return Array.isArray(payload?.results) ? payload.results : [];
}

class FicrCrawler {
  constructor(seasonId = 242, meetingUrl, options = {}) {
    this.seasonId = seasonId;
    this.meetingUrl = meetingUrl;
    this.finEventId = CrawlUtil.finEventIdParam(options.finEventId); // (`_meta.fin_event_id` of the LT4: the board row)
    this.layoutType = 4;
    this.apiClient = new FicrApiClient({
      apiBaseUrl: options.apiBaseUrl,
      fetchImpl: options.fetchImpl || fetch,
      maxRetries: options.maxRetries ?? 2,
      requestDelayMs: options.requestDelayMs ?? 0
    });
    this.browserFactory = options.browserFactory || (() => puppeteer.launch({
      headless: true,
      args: ['--no-sandbox', '--disable-setuid-sandbox', '--disable-dev-shm-usage']
    }));
    this.fallbackLoader = options.fallbackLoader;
    this.warnings = [];
    this.eventDefinitions = new Map();
    this.categoryDefinitions = new Map();
    this.resultIndex = new Map();
    this.athleteIds = new Set();
  }

  async run() {
    let output;
    try {
      const source = this.parseMeetingUrl(this.meetingUrl);
      CrawlUtil.updateStatus(`[ficr-crawler] Starting crawl for season ${this.seasonId}...`);
      try {
        output = await this.crawlFromApi(source);
      } catch (error) {
        this.warn(`Direct FICR API crawl failed: ${error.message}; trying browser fallback.`);
        output = await this.crawlWithBrowser(source);
      }

      if (this.warnings.length && output && !output.crawlerWarnings) {
        output.crawlerWarnings = [...this.warnings];
      }
      const outputPath = this.writeOutput(output);
      CrawlUtil.updateStatus(`Saved "${path.basename(outputPath)}"`, 'OK, done, idle');
      return output;
    } catch (error) {
      CrawlUtil.updateStatus(`FICR crawl failed: ${error.message}`, 'ERROR');
      throw error;
    }
  }

  resetCrawlState() {
    this.warnings = [];
    this.eventDefinitions.clear();
    this.categoryDefinitions.clear();
    this.resultIndex.clear();
    this.athleteIds.clear();
  }

  parseMeetingUrl(meetingUrl = this.meetingUrl) {
    if (!meetingUrl || !/^https?:\/\/nuoto\.ficr\.it\//i.test(meetingUrl)) {
      throw new Error('meeting_url must be a nuoto.ficr.it URL');
    }

    const parsed = new URL(meetingUrl);
    const route = (parsed.hash || parsed.pathname).replace(/^#?\/?/, '');
    const parts = route.split('/').map(decodeSegment);
    // All meeting pages share the same <description>/<year>/<eqCode>/<meeting>
    // layout; the crawler only needs the identifiers, so any of them works.
    const supportedPages = ['tempi', 'programma', 'iscritti', 'resultatleta'];
    if (parts[0] !== 'NUO' || !supportedPages.includes(parts[1]) || parts.length < 6) {
      throw new Error(`Unsupported FICR URL; expected #/NUO/{${supportedPages.join('|')}}/<description>/<year>/<eqCode>/<meeting>`);
    }

    const source = {
      sport: parts[0],
      page: parts[1],
      description: fixMojibake(parts[2]),
      year: parts[3],
      eqCode: parts[4],
      meeting: parts[5],
      category: parts[6] || null,
      event: parts[7] || null,
      battery: parts[8] || null,
      turn: parts[9] || null
    };
    if (!/^\d{4}$/.test(source.year) || !source.eqCode || !source.meeting) {
      throw new Error('Incomplete FICR meeting identifiers in URL');
    }
    return source;
  }

  async crawlFromApi(source) {
    this.resetCrawlState();
    const header = await this.loadDescription(source);
    const categories = await this.loadCategories(source);
    if (!categories.length) throw new Error('FICR returned no result categories');

    const output = this.createOutput(source, header);
    const athleteQueue = new Map();
    let categoryCount = 0;

    for (const category of categories) {
      const categoryId = category.ct_Categoria;
      if (!categoryId) continue;
      const gender = normalizeGender(category.ct_Sesso);
      this.categoryDefinitions.set(categoryId, { ...category, gender });
      const events = await this.loadEvents(source, categoryId);
      categoryCount += 1;
      CrawlUtil.updateStatus(`FICR category ${categoryId}: ${events.length} events`, 'OK, running', categoryCount, categories.length);

      for (const event of events) {
        const definition = this.buildEventDefinition(event, category, source);
        this.eventDefinitions.set(this.eventKey(definition), definition);
        const subcategories = await this.loadSubcategories(source, categoryId, event.tg_TipoGara);
        const context = { source, categoryId, event, definition, subcategories, output, athleteQueue };
        if (definition.relay) await this.crawlRelayEvent(context);
        else await this.crawlIndividualEvent(context);
      }
    }

    await this.enrichAthletes(output, source, athleteQueue);
    this.stripInternalFields(output);
    return output;
  }

  // An individual event. FICR lists an event's subcategories by the age in the year the season ends, but filters
  // each subcategory's rows by the age in the meeting's year: a swimmer born in a band's boundary year can be in
  // no subcategory answer, or in the band below (backlog K1). So the event summary ('*') is the row set, one row
  // per competitor ('Conc'); the subcategory answers only label the rows (category, and the position when the site
  // gives one). A row no subcategory returns gets no category: Data-Fix computes it from the year of birth.
  async crawlIndividualEvent(context) {
    const { source, categoryId, event, definition, subcategories, output, athleteQueue } = context;
    const summary = await this.loadResults(source, categoryId, event.tg_TipoGara, '*');
    if (summary.staffetta === true) return this.crawlRelayEvent(context);

    const labels = new Map();
    for (const item of subcategories) {
      const rawCategory = item.ct_Categoria;
      if (!rawCategory) continue;
      const payload = await this.loadResults(source, categoryId, event.tg_TipoGara, rawCategory);
      rowsOf(payload).forEach((row) => {
        const key = this.competitorKey(row);
        if (!labels.has(key)) labels.set(key, { rawCategory, row });
      });
    }

    // The summary rows, then the rows only a subcategory returned (a summary missing a row, or empty): never dropped.
    const summaryRows = rowsOf(summary);
    const summaryKeys = new Set(summaryRows.map((row) => this.competitorKey(row)));
    const labelOnlyRows = [...labels.entries()].filter(([key]) => !summaryKeys.has(key)).map(([, label]) => label.row);
    const rows = [...summaryRows, ...labelOnlyRows];
    const eventOutput = this.ensureEvent(output, definition);
    const eventName = `FICR event ${definition.eventCode} (${definition.eventGender})`;
    if (rows.length === 0) {
      this.warn(`${eventName}: no result (neither the event summary nor any subcategory returned a row).`);
    } else if (summaryRows.length === 0) {
      this.warn(`${eventName}: the event summary is empty, so its ${labelOnlyRows.length} rows come from the subcategories ` +
        'only (a swimmer in no subcategory answer may be missing).');
    } else if (labelOnlyRows.length > 0) {
      this.warn(`${eventName}: ${labelOnlyRows.length} rows only in the subcategories (not in the event summary): kept.`);
    }
    let unlabelled = 0;
    rows.forEach((row) => {
      const label = labels.get(this.competitorKey(row));
      if (!label) unlabelled += 1;
      const result = this.normalizeResultRow({
        row: { ...row, Pos: label ? label.row.Pos : undefined },
        definition,
        category: label ? this.normalizeCategory(label.rawCategory, subcategories, false) : null,
        rawCategory: label ? label.rawCategory : null,
        output,
        athleteQueue
      });
      if (result) this.addResult(eventOutput, result);
    });
    if (unlabelled > 0) {
      this.warn(`${eventName}: ${unlabelled} rows only in the event summary ` +
        '(no subcategory returned them): their category is left to Data-Fix.');
    }
    return eventOutput;
  }

  // A relay event: the subcategory answers, else (all empty) the summary rows without category.
  async crawlRelayEvent({ source, categoryId, event, definition, subcategories, output, athleteQueue }) {
    const requestedCategories = subcategories.length
      ? subcategories.map((item) => item.ct_Categoria).filter(Boolean)
      : ['*'];
    let resultCount = 0;
    // categoryUnknown: summary rows of a relay event; the site did not say
    // which category each relay belongs to and none is invented.
    const appendRows = (resultPayload, rawCategory, { categoryUnknown = false } = {}) => {
      const rows = rowsOf(resultPayload);
      const normalizedCategory = categoryUnknown ? null : this.normalizeCategory(rawCategory, subcategories, true);
      const eventOutput = this.ensureEvent(output, definition);
      rows.forEach((row) => {
        const result = this.normalizeResultRow({
          row, definition: { ...definition, relay: true }, category: normalizedCategory, rawCategory, output, athleteQueue
        });
        if (result) this.addResult(eventOutput, result);
      });
      resultCount += rows.length;
    };

    for (const rawCategory of requestedCategories) {
      appendRows(await this.loadResults(source, categoryId, event.tg_TipoGara, rawCategory), rawCategory);
    }
    if (resultCount === 0 && requestedCategories[0] !== '*') {
      const summary = await this.loadResults(source, categoryId, event.tg_TipoGara, '*');
      appendRows(summary, null, { categoryUnknown: true });
      const relayCount = rowsOf(summary).length;
      if (relayCount > 0) {
        this.warn(`FICR relay categories of event ${definition.eventCode} (${definition.eventGender}) are unknown: ` +
          `the site returned no per-category rows, so its ${relayCount} relays come from the summary without category.`);
      }
    }
  }

  // The competitor of a result row: its 'Conc' (one per entry in the event), else its name, year and team (two
  // homonyms of two teams are two competitors).
  competitorKey(row) {
    const conc = nullable(row.Conc);
    return conc !== null
      ? `conc|${conc}`
      : `name|${clean(row.Cognome)}|${clean(row.Nome)}|${clean(row.Anno)}|${clean(row.Sq || row.Soc)}`;
  }

  async crawlWithBrowser(source) {
    if (typeof this.fallbackLoader === 'function') {
      return this.fallbackLoader(source, this);
    }

    let browser;
    try {
      browser = await this.browserFactory();
      const page = await browser.newPage();
      await page.goto(this.meetingUrl, { waitUntil: 'networkidle2', timeout: 45000 });
      const browserFetch = async (url, init) => page.evaluate(async ({ requestUrl, requestInit }) => {
        const response = await fetch(requestUrl, requestInit);
        return { ok: response.ok, status: response.status, body: await response.json() };
      }, { requestUrl: url, requestInit: init });
      const previousFetch = this.apiClient.fetchImpl;
      this.apiClient.fetchImpl = async (url, init) => {
        const response = await browserFetch(url, init);
        return {
          ok: response.ok,
          status: response.status,
          async json() { return response.body; }
        };
      };
      try {
        return await this.crawlFromApi(source);
      } finally {
        this.apiClient.fetchImpl = previousFetch;
      }
    } finally {
      if (browser) await browser.close();
    }
  }

  loadDescription(source) { return this.apiClient.loadDescription(source); }

  loadCategories(source) { return this.apiClient.loadCategories(source); }

  loadEvents(source, categoryId) { return this.apiClient.loadEvents(source, categoryId); }

  loadSubcategories(source, categoryId, eventId) {
    return this.apiClient.loadSubcategories(source, categoryId, eventId);
  }

  loadResults(source, categoryId, eventId, subcategoryId) {
    return this.apiClient.loadResults(source, categoryId, eventId, subcategoryId);
  }

  loadAthlete(source, athleteId) { return this.apiClient.loadAthlete(source, athleteId); }

  createOutput(source, header) {
    const dateInfo = parseHeaderDates(header.ma_LuogoData, header.ma_DataRiferimento);
    const meetingName = normalizeMeetingName(fixMojibake(header.ma_Descrizione || source.description));
    return {
      title: meetingName,
      dates: dateInfo.dates,
      place: dateInfo.place,
      meetingName,
      competitionType: 'Master',
      layoutType: this.layoutType,
      seasonId: this.seasonId,
      meetingURL: this.meetingUrl,
      swimmers: {},
      teams: {},
      events: []
    };
  }

  buildEventDefinition(event, category, source) {
    const sourceEventCode = String(event.tg_Sigla || event.tg_MappaturaImportazione || '').toUpperCase();
    const eventStroke = strokeCode(event.tg_Stile, sourceEventCode);
    const eventCode = normalizeEventCode(sourceEventCode);
    const relay = event.tg_AStaffetta === true || Number(event.tg_NumeroFrazionisti) > 0 || /^\d+X\d+/i.test(eventCode);
    return {
      eventCode,
      sourceEventCode,
      eventGender: normalizeGender(category.ct_Sesso) || 'X',
      eventLength: relay ? relayDistance(eventCode, event.tg_Distanza) : String(event.tg_Distanza || eventCode.match(/^\d+/)?.[0] || ''),
      eventStroke,
      eventDescription: event.tg_Descrizione || eventCode,
      relay,
      sourceCategory: category.ct_Categoria,
      sourceEventId: String(event.tg_TipoGara),
      sourceDescription: source.description
    };
  }

  normalizeResultRow({ row, definition, category, rawCategory, output, athleteQueue }) {
    const teamName = clean(row.Sq || row.Soc);
    const timing = cleanNullable(row.Tempo);
    const disqualified = row.Causa !== null && row.Causa !== undefined && row.Causa !== '';
    // Only a valid timed row is ranked; DSQ / absent / not classified rows get no rank.
    // The rank is the site's own (most rows give none): never computed here, Data-Fix ranks every program.
    const hasTime = !!timing && /^\d/.test(timing);
    const hasPosition = row.Pos !== undefined && row.Pos !== null && row.Pos !== '';
    const ranking = !disqualified && hasTime && hasPosition ? row.Pos : null;
    // The site's row state ('sigla'): CL classified; anything else (NP: did not start...) is kept as the row's
    // printed marker, read by Data-Fix (Import::ResultOutcome).
    const status = clean(row.sigla).toUpperCase();
    const common = {
      ranking,
      team: this.addTeam(output, teamName),
      timing,
      category,
      heat: nullable(row.Batteria),
      // (the rows give no place in the heat: never the heat number)
      heat_position: null,
      lane: nullable(row.Corsia),
      standard_points: positiveOrNull(row.PuntiAss),
      team_points: positiveOrNull(row.PuntiSottoCat),
      meeting_points: positiveOrNull(row.PuntiP),
      disqualified
    };
    if (status && status !== 'CL') common.status = status;

    if (definition.relay) {
      return {
        relay: true,
        ...common,
        relay_name: teamName,
        source_category: rawCategory,
        source_competitor_id: nullable(row.Conc)
      };
    }

    const firstName = clean(row.Nome);
    const lastName = clean(row.Cognome);
    const year = nullable(row.Anno);
    if (!firstName && !lastName && !row.Numero && !row.Conc) return null;
    const gender = normalizeGender(row.Sex) || definition.eventGender;
    const swimmerKey = this.addSwimmer(output, {
      gender,
      firstName,
      lastName,
      year,
      teamName,
      badge: row.Codice,
      sourceId: row.Numero
    });
    const athleteId = nullable(row.Numero);
    if (athleteId !== null) athleteQueue.set(String(athleteId), { swimmerKey, athleteId });
    const result = {
      ...common,
      swimmer: swimmerKey,
      nation: nullable(row.Naz),
      gender,
      source_category: rawCategory,
      source_competitor_id: nullable(row.Conc),
      source_badge: nullable(row.Codice)
    };
    return result;
  }

  async enrichAthletes(output, source, athleteQueue) {
    let index = 0;
    for (const { swimmerKey, athleteId } of athleteQueue.values()) {
      index += 1;
      CrawlUtil.updateStatus(`FICR athlete enrichment ${index}/${athleteQueue.size}`, 'OK, running', index, athleteQueue.size);
      try {
        const payload = await this.loadAthlete(source, athleteId);
        this.mergeAthlete(output, swimmerKey, payload, athleteId);
      } catch (error) {
        this.warn(`Unable to enrich FICR athlete ${athleteId}: ${error.message}`);
      }
    }
  }

  mergeAthlete(output, swimmerKey, payload, athleteId) {
    const athlete = payload.atleta || {};
    const history = Array.isArray(payload.tempi) ? payload.tempi : [];
    const swimmer = output.swimmers[swimmerKey];
    if (swimmer) {
      swimmer.lastName = swimmer.lastName || clean(athlete.Cognome);
      swimmer.firstName = swimmer.firstName || clean(athlete.Nome);
      swimmer.year = swimmer.year || nullable(athlete.Anno);
      swimmer.team = swimmer.team || this.addTeam(output, clean(athlete.Soc));
      swimmer.gender = swimmer.gender || normalizeGender(athlete.Sex) || null;
      swimmer.source_badge = swimmer.source_badge || nullable(athlete.Codice);
      swimmer.source_athlete_id = swimmer.source_athlete_id || athleteId;
    }
    const groups = groupHistory(history);
    groups.forEach((rows) => {
      const first = rows[0];
      const definition = this.findEventDefinition(first.TipoGara, swimmer?.gender);
      if (!definition || definition.relay) return;
      const eventOutput = output.events.find((item) => this.eventKey(item) === this.eventKey(definition));
      // The history never adds a result (every swim is in the event summary).
      const { result: existing, count } = this.historyOwner(eventOutput ? eventOutput.results : [], swimmerKey, first);
      if (!existing) {
        const what = count > 1 ? `fits ${count} results` : 'matches no result';
        this.warn(`FICR athlete ${athleteId}: the history of event ${definition.eventCode} ${what}; its laps are skipped.`);
        return;
      }
      const orderedRows = rows
        .filter((row) => Number(row.Metri) > 0)
        .sort((a, b) => Number(a.Metri) - Number(b.Metri));
      const eventLength = Number(String(definition.eventLength).replace(/\D/g, ''));
      const intermediateRows = eventLength > 50
        ? orderedRows.filter((row) => Number(row.Metri) < eventLength)
        : [];
      existing.laps = intermediateRows.map((row, index, all) => ({
        distance: `${Number(row.Metri)}m`,
        timing: cleanNullable(row.Tempo),
        delta: deltaTiming(cleanNullable(row.Tempo), index > 0 ? all[index - 1].Tempo : null),
        position: nullable(row.Pos)
      }));
      existing.timing = existing.timing || cleanNullable(orderedRows[orderedRows.length - 1]?.Tempo);
    });
  }

  // The result a history group (rows of one swim) gives its laps to: the one of the same entry ('NumConc' = the
  // row's 'Conc', compared as text), else the swimmer's only result with no other entry number, narrowed to the
  // group's heat and lane when the swimmer has several. Returns { result } or { count } (0: none; 2 or more: which
  // one is unknown, no laps rather than laps on the wrong swim).
  historyOwner(results, swimmerKey, row) {
    const competitor = nullable(row.NumConc);
    const entryOf = (result) => nullable(result.source_competitor_id);
    if (competitor !== null) {
      const same = results.find((result) => entryOf(result) !== null && String(entryOf(result)) === String(competitor));
      if (same) return { result: same };
    }
    let candidates = results.filter((result) => !result.relay && result.swimmer === swimmerKey &&
      (competitor === null || entryOf(result) === null));
    if (candidates.length > 1) {
      const placed = candidates.filter((result) => String(result.heat) === String(nullable(row.Batteria)) &&
        String(result.lane) === String(nullable(row.Corsia)));
      if (placed.length > 0) candidates = placed;
    }
    return candidates.length === 1 ? { result: candidates[0] } : { count: candidates.length };
  }

  findEventDefinition(eventId, gender) {
    const candidates = [...this.eventDefinitions.values()].filter((definition) => definition.sourceEventId === String(eventId));
    return candidates.find((definition) => !gender || definition.eventGender === gender) || candidates[0];
  }

  ensureEvent(output, definition) {
    const key = this.eventKey(definition);
    let event = output.events.find((item) => this.eventKey(item) === key);
    if (!event) {
      event = {
        eventCode: definition.eventCode,
        eventGender: definition.eventGender,
        eventLength: definition.eventLength,
        eventStroke: definition.eventStroke,
        eventDescription: definition.eventDescription,
        relay: definition.relay,
        results: []
      };
      output.events.push(event);
    }
    return event;
  }

  addResult(event, result) {
    const key = result.relay
      ? `relay|${result.team}|${result.category}|${result.timing}|${result.lane || ''}|${result.heat || ''}|${result.source_competitor_id || ''}`
      : (result.source_competitor_id !== null && result.source_competitor_id !== undefined
        ? `conc|${result.source_competitor_id}|${result.heat || ''}|${result.swimmer}`
        : `${result.swimmer}|${result.category}|${result.heat || ''}`);
    if (!event.results.some((item) => item.__key === key)) {
      result.__key = key;
      event.results.push(result);
    }
  }

  addTeam(output, teamName) {
    const name = clean(teamName);
    if (!name) return '';
    const key = CrawlUtil.createTeamKey(name);
    if (!output.teams[key]) output.teams[key] = { name };
    return key;
  }

  addSwimmer(output, { gender, firstName, lastName, year, teamName, badge, sourceId }) {
    const team = this.addTeam(output, teamName);
    const key = CrawlUtil.createSwimmerKey(gender, lastName, firstName, year, teamName);
    if (!output.swimmers[key]) {
      output.swimmers[key] = {
        lastName: clean(lastName),
        firstName: clean(firstName),
        gender: normalizeGender(gender) || null,
        year: nullable(year),
        team,
        source_badge: nullable(badge),
        source_athlete_id: nullable(sourceId)
      };
    }
    return key;
  }

  normalizeCategory(rawCode, subcategories = [], relay = false) {
    const raw = clean(rawCode);
    const item = subcategories.find((candidate) => candidate.ct_Categoria === raw);
    const description = clean(item?.ct_Descrizione);
    const range = description.match(/(\d{2,3})\s*[-–]\s*(\d{2,3})/);
    if (relay && range) return `${range[1]}-${range[2]}`;
    if (range && /master/i.test(description)) return `M${range[1]}`;
    // "Under"/"assoluti"-style categories have season-dependent codes (e.g., U25);
    // keep the raw source code here and let the DataFix pipeline resolve it.
    if (/under|assolut/i.test(description) || /^UN/i.test(raw)) return raw || null;
    const age = raw.match(/^(?:M)?(\d{2,3})[FMX]?$/i);
    if (age) return `M${age[1]}`;
    if (relay && /^\d{2,3}[FMX]?$/i.test(raw)) {
      const start = Number(raw.match(/\d+/)[0]) * 10;
      return `${start}-${start + (start < 120 ? 19 : 39)}`;
    }
    return raw || null;
  }

  eventKey(event) {
    return `${event.eventCode}|${event.eventGender}|${event.relay ? 'R' : 'I'}`;
  }

  stripInternalFields(output) {
    output.events.forEach((event) => event.results.forEach((result) => delete result.__key));
    if (this.warnings.length) output.crawlerWarnings = this.warnings;
  }

  outputFilename(output) {
    const date = CrawlUtil.parseFirstMeetingDate(output.dates) || 'xxxx-xx-xx';
    const name = CrawlUtil.sanitizeForFilename(output.meetingName || 'ficr-results');
    return `${date}-${name}-lt${this.layoutType}.json`;
  }

  writeOutput(output) {
    const filename = this.outputFilename(output);
    const folder = CrawlUtil.assertDestFolder('data/results.new', this.seasonId);
    const outputPath = path.join(folder, filename);
    const linked = CrawlUtil.withFinEventLink(output, this.finEventId, outputPath); // (the board row of the crawl)
    fs.writeFileSync(outputPath, JSON.stringify(linked, null, 2), 'utf8');
    return outputPath;
  }

  warn(message) {
    this.warnings.push(message);
    console.warn(`[ficr-crawler] ${message}`);
  }
}

module.exports = FicrCrawler;
module.exports.parseHeaderDates = parseHeaderDates;
module.exports.normalizeCategory = (raw, subcategories, relay) => new FicrCrawler().normalizeCategory(raw, subcategories, relay);
module.exports.deltaTiming = deltaTiming;
