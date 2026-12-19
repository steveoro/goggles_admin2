const fs = require('fs');
const path = require('path');
const { expect } = require('chai');
const FicrCrawler = require('../server/ficr-crawler');
const FicrUtil = require('../server/ficr-crawler-utils');

const fixture = JSON.parse(fs.readFileSync(
  path.resolve(__dirname, '../data/samples/ficr/ficr-brescia.json'),
  'utf8'
));

const meetingUrl = "https://nuoto.ficr.it/#/NUO/tempi/25'%20TROFEO%20ACSI%20CITTA'%20DI%20BRESCIA/2023/29/5/AAF/3";

function response(body) {
  return { ok: true, status: 200, json: async () => body };
}

// A fetch answering from a fixture in the ficr-brescia.json shape; a result or athlete it does not hold answers
// empty (as the site does for an empty subcategory).
function fixtureFetchFor(data) {
  return (url) => {
    const values = new URL(url).pathname.split('/').filter(Boolean).slice(2);
    const type = values[values.indexOf('get') + 1];

    if (type === 'descrizione') return response(data.description);
    if (type === 'categorie') return response(data.categories);
    if (type === 'gare') return response(data.events[values.at(-1)]);
    if (type === 'sottocategorie') return response(data.subcategories[`${values.at(-2)}/${values.at(-1)}`]);
    if (type === 'result') {
      return response(data.results[`${values.at(-5)}/${values.at(-4)}/${values.at(-1)}`] ||
        { code: 200, status: true, data: { results: [], staffetta: false } });
    }
    if (type === 'atleta') {
      return response(data.athletes[values.at(-1)] || { code: 200, status: true, data: { atleta: {}, tempi: [] } });
    }
    throw new Error(`No fixture for ${url}`);
  };
}

const fixtureFetch = fixtureFetchFor(fixture);

function loadSample(name) {
  return JSON.parse(fs.readFileSync(path.resolve(__dirname, `../data/samples/ficr/${name}`), 'utf8'));
}

describe('FicrCrawler', () => {
  it('parses a FICR hash URL and normalizes category codes', () => {
    const crawler = new FicrCrawler(242, meetingUrl, { fetchImpl: fixtureFetch });
    const source = crawler.parseMeetingUrl();

    expect(source).to.include({ year: '2023', eqCode: '29', meeting: '5', category: 'AAF', event: '3' });
    expect(crawler.normalizeCategory('25F', [
      { ct_Categoria: '25F', ct_Descrizione: 'M25 Master Femmine 25 - 29' }
    ], false)).to.equal('M25');
    expect(crawler.normalizeCategory('10X', [
      { ct_Categoria: '10X', ct_Descrizione: 'Master Misti 100 - 119' }
    ], true)).to.equal('100-119');
    // "Under"-type codes are season-dependent: pass the raw code through and
    // let the DataFix pipeline resolve it against the season's CategoryTypes
    expect(crawler.normalizeCategory('UNF', [
      { ct_Categoria: 'UNF', ct_Descrizione: 'Under 25' }
    ], false)).to.equal('UNF');
    expect(FicrUtil.normalizeEventCode('200MX')).to.equal('200MI');
    expect(FicrUtil.normalizeEventCode('4X50MX')).to.equal('4X50MI');
    expect(FicrUtil.normalizeMeetingName("25' TROFEO ACSI")).to.equal('25° TROFEO ACSI');
    expect(crawler.buildEventDefinition(
      { tg_Sigla: '200MX', tg_Stile: 'M', tg_Distanza: 200, tg_AStaffetta: false, tg_TipoGara: 16 },
      { ct_Categoria: 'AAF', ct_Sesso: 'F' },
      source
    )).to.include({ eventCode: '200MI', eventStroke: 'MI', eventLength: '200' });
    expect(crawler.outputFilename({ dates: '2023-01-29', meetingName: 'Brescia Meeting' }))
      .to.equal('2023-01-29-Brescia_Meeting-lt4.json');
  });

  it('parses FICR page-URL variants and tolerates special characters in names', () => {
    const crawler = new FicrCrawler(262, null, { fetchImpl: fixtureFetch });
    const parse = (url) => crawler.parseMeetingUrl(url);

    // Actual reported URL: same meeting shown by the "programma" page.
    const source = parse('https://nuoto.ficr.it/#/NUO/programma/25%C3%82%C2%B0Trofeo%20Master%20Citt%C3%83%C2%A0%20di%20Verolanuova/2026/29/27');
    expect(source).to.include({ page: 'programma', year: '2026', eqCode: '29', meeting: '27' });
    expect(source.description).to.equal('25°Trofeo Master Città di Verolanuova');

    // Other meeting pages share the same identifier layout.
    expect(parse('https://nuoto.ficr.it/#/NUO/iscritti/x/2026/29/27/AAF/3'))
      .to.include({ page: 'iscritti', meeting: '27', category: 'AAF', event: '3' });
    expect(parse('https://nuoto.ficr.it/#/NUO/resultatleta/x/2026/29/27/AAF'))
      .to.include({ page: 'resultatleta', meeting: '27' });
    // Path-style URLs (no fragment) parse as well.
    expect(parse('https://nuoto.ficr.it/NUO/tempi/desc/2026/29/5'))
      .to.include({ page: 'tempi', meeting: '5' });

    // Unsupported pages keep failing.
    expect(() => parse('https://nuoto.ficr.it/#/NUO/generalschedule/2026/29/x'))
      .to.throw(/Unsupported FICR URL/);
    expect(() => parse('https://nuoto.ficr.it/#/NUO/pdf/desc/2026/29/27'))
      .to.throw(/Unsupported FICR URL/);

    // Encoded names never break decoding.
    expect(FicrUtil.decodeSegment('25%C2%B0Trofeo')).to.equal('25°Trofeo');
    expect(FicrUtil.decodeSegment('25%B0Trofeo')).to.equal('25°Trofeo'); // escape()-style
    expect(FicrUtil.decodeSegment('Citt%E0')).to.equal('Città');
    expect(FicrUtil.decodeSegment('%u00B0ed.')).to.equal('°ed.');
    expect(FicrUtil.decodeSegment('50% off')).to.equal('50% off');

    // Double-encoded (mojibake) descriptions are repaired; clean names pass through.
    // ('Ã ' here is really Ã + NBSP, i.e. the mis-decoded UTF-8 pair for 'à')
    expect(FicrUtil.fixMojibake('25Â°Trofeo Master CittÃ  di Verolanuova'))
      .to.equal('25°Trofeo Master Città di Verolanuova');
    expect(FicrUtil.fixMojibake("CITTA' DI BRESCIA")).to.equal("CITTA' DI BRESCIA");
    expect(FicrUtil.fixMojibake('SÃO PAULO')).to.equal('SÃO PAULO');

    const output = crawler.createOutput(source, {
      ma_Descrizione: '25Â°Trofeo Master CittÃ  di Verolanuova',
      ma_LuogoData: 'Verolanuova, Dal 25/10/2026 al 25/10/2026'
    });
    expect(output.meetingName).to.equal('25°Trofeo Master Città di Verolanuova');
  });

  it('builds LT4 events, category-bound ranks, points, and laps from API payloads', async () => {
    const crawler = new FicrCrawler(242, meetingUrl, { fetchImpl: fixtureFetch, maxRetries: 0 });
    const output = await crawler.crawlFromApi(crawler.parseMeetingUrl());

    expect(output.layoutType).to.equal(4);
    expect(output.meetingName).to.equal("25° TROFEO ACSI CITTA' DI BRESCIA");
    expect(output.dates).to.equal('2023-01-29');
    expect(output.place).to.equal('BRESCIA');
    expect(output.events).to.have.lengthOf(2);

    const individualEvent = output.events.find((event) => event.relay === false);
    const individual = individualEvent.results[0];
    expect(individual).to.include({ ranking: null, category: 'M25', timing: '29.83', lane: 5 });
    expect(individual.standard_points).to.equal(812);
    expect(individual.team_points).to.equal(3);
    expect(individual.meeting_points).to.equal(7);
    expect(individual.laps.map((lap) => lap.distance)).to.deep.equal(['50m', '100m']);
    expect(individual.laps[1].delta).to.equal("37.90");
    expect(output.swimmers[individual.swimmer]).to.include({ gender: 'F', year: 1997 });

    const relayEvent = output.events.find((event) => event.relay === true);
    expect(relayEvent.eventCode).to.equal('4X50SL');
    expect(relayEvent.eventGender).to.equal('X');
    // the per-category request of the relay returns nothing: summary rows carry no category
    expect(relayEvent.results[0]).to.include({ ranking: null, category: null, relay: true });
    expect(output.crawlerWarnings.join(' ')).to.match(/relay categories of event 4X50SL.*unknown/);
    expect(relayEvent.results[0].standard_points).to.equal(null);
  });

  it('does not create a final-only lap for a 50m event', () => {
    const crawler = new FicrCrawler(242, meetingUrl, { fetchImpl: fixtureFetch });
    const source = crawler.parseMeetingUrl();
    const definition = crawler.buildEventDefinition(
      { tg_Sigla: '50SL', tg_Stile: 'L', tg_Distanza: 50, tg_AStaffetta: false, tg_TipoGara: 3 },
      { ct_Categoria: 'AAF', ct_Sesso: 'F' },
      source
    );
    const swimmerKey = 'F|ANON|SWIMMER|1990|TEAM';
    const output = {
      events: [{ ...definition, results: [{ swimmer: swimmerKey, category: 'M25', timing: '29.83' }] }],
      swimmers: { [swimmerKey]: { gender: 'F' } },
      teams: {}
    };

    crawler.eventDefinitions.set(crawler.eventKey(definition), definition);
    crawler.mergeAthlete(output, swimmerKey, {
      atleta: { Nome: 'ANON', Cognome: 'SWIMMER', Sex: 'F', Anno: 1990 },
      tempi: [{ TipoGara: 3, Categoria: 'AAF', Metri: 50, Tempo: '29.83', Batteria: 1, Corsia: 1 }]
    }, 1);

    expect(output.events[0].results[0].laps).to.deep.equal([]);
  });

  it('continues with a fallback loader when direct API acquisition fails', async () => {
    const crawler = new FicrCrawler(242, meetingUrl, {
      fetchImpl: async () => ({ ok: false, status: 503, json: async () => ({}) }),
      maxRetries: 0,
      fallbackLoader: async () => ({ layoutType: 4, events: [], swimmers: {}, teams: {} })
    });

    const output = await crawler.run();
    expect(output.layoutType).to.equal(4);
    expect(output.events).to.deep.equal([]);
    expect(output.crawlerWarnings[0]).to.match(/trying browser fallback/i);
  });

  function customFetch(results, subcategories, event) {
    return (url) => {
      const values = new URL(url).pathname.split('/').filter(Boolean).slice(2);
      const type = values[values.indexOf('get') + 1];
      if (type === 'descrizione') return response(fixture.description);
      if (type === 'categorie') return response({ code: 200, status: true, data: [{ ct_Categoria: 'AAX', ct_Sesso: 'X' }] });
      if (type === 'gare') return response({ code: 200, status: true, data: [event] });
      if (type === 'sottocategorie') return response({ code: 200, status: true, data: subcategories });
      if (type === 'result') {
        return response({ code: 200, status: true, data: results[values.at(-1)] || { results: [], staffetta: event.tg_AStaffetta } });
      }
      return response({ code: 404, status: false, data: {} });
    };
  }

  const relayRow = (conc, time, lane, extra = {}) => ({
    Conc: conc, Nome: null, Cognome: null, Numero: null, Soc: 'TEAM A', Sq: 'TEAM A',
    Tempo: time, Corsia: lane, Batteria: 1, Causa: null, ...extra
  });

  it('files summary-only relays without category and warns', async () => {
    const event = { tg_TipoGara: 1, tg_Descrizione: '4X50m SL', tg_Sigla: '4X50SL', tg_AStaffetta: true, tg_NumeroFrazionisti: 4, tg_Distanza: 200, tg_Stile: 'L' };
    const subcategories = [{ ct_Categoria: '10X', ct_Descrizione: 'Master Misti 100 - 119' }, { ct_Categoria: '16X', ct_Descrizione: 'Master Misti 160 - 199' }];
    const results = {
      '*': { staffetta: true, results: [relayRow(1, "1'52.50", 4, { Pos: 1 }), relayRow(2, "1'58.10", 5, { Pos: 2 }), relayRow(3, "1'52.50", 6, { Pos: 3, Sq: 'TEAM B', Soc: 'TEAM B' })] }
    };
    const crawler = new FicrCrawler(242, meetingUrl, { fetchImpl: customFetch(results, subcategories, event), maxRetries: 0 });
    const output = await crawler.crawlFromApi(crawler.parseMeetingUrl());

    const rows = output.events[0].results;
    expect(rows).to.have.lengthOf(3);
    rows.forEach((row) => {
      expect(row.relay).to.equal(true);
      expect(row.category).to.equal(null);
    });
    expect(output.crawlerWarnings).to.have.lengthOf(1);
    expect(output.crawlerWarnings[0]).to.match(/4X50SL.*3 relays/);
  });

  it('ranks only valid timed rows and never invents a position', async () => {
    const event = { tg_TipoGara: 4, tg_Descrizione: '50 SL', tg_Sigla: '50SL', tg_AStaffetta: false, tg_Distanza: 50, tg_Stile: 'L' };
    const subcategories = [{ ct_Categoria: '25F', ct_Descrizione: 'M25 Master Femmine 25 - 29' }];
    const person = (n, extra) => ({
      Conc: n, Nome: `N${n}`, Cognome: `C${n}`, Sex: 'F', Anno: 1990 + n, Numero: null,
      Soc: 'TEAM A', Sq: 'TEAM A', Corsia: n, Batteria: 1, Causa: null, ...extra
    });
    const labelled = [
      person(1, { Tempo: '30.00', Pos: 2, Causa: 'Falsa partenza' }),
      person(2, { Tempo: null }),
      person(3, { Tempo: '31.00', Pos: 1 }),
      person(4, { Tempo: '32.00' })
    ];
    const results = {
      '25F': { staffetta: false, results: labelled },
      '*': { staffetta: false, results: labelled.map(({ Pos, ...row }) => row) } // (the summary gives no position)
    };
    const crawler = new FicrCrawler(242, meetingUrl, { fetchImpl: customFetch(results, subcategories, event), maxRetries: 0 });
    const output = await crawler.crawlFromApi(crawler.parseMeetingUrl());

    const rows = output.events[0].results;
    expect(rows.map((row) => row.ranking)).to.deep.equal([null, null, 1, null]);
    expect(rows[0].disqualified).to.equal(true);
    // (a valid row without a position is no warning: Data-Fix ranks every program)
    expect(output.crawlerWarnings).to.equal(undefined);
  });

  describe('an individual event: the event summary is the row set', () => {
    // FICR lists an event's subcategories by the age in the year the season ends, but filters each subcategory's
    // rows by the age in the meeting's year: a swimmer born in a band's boundary year can be in no subcategory
    // answer (backlog K1). Both fixtures are recorded answers, trimmed, with fake names.
    const boundary = loadSample('ficr-boundary.json');
    const overlap = loadSample('ficr-overlap.json');
    const boundaryUrl = 'https://nuoto.ficr.it/#/NUO/tempi/Indoor/2026/22/2000/AAX/21';
    const overlapUrl = 'https://nuoto.ficr.it/#/NUO/tempi/Verolanuova/2026/29/27/AAX/1';

    async function crawl(data, url) {
      const crawler = new FicrCrawler(262, url, { fetchImpl: fixtureFetchFor(data), maxRetries: 0 });
      return crawler.crawlFromApi(crawler.parseMeetingUrl());
    }

    it('keeps a swimmer that only the event summary returns, with no category', async () => {
      const output = await crawl(boundary, boundaryUrl);
      const results = output.events[0].results;

      expect(results).to.have.lengthOf(4);
      expect(results.find((result) => result.source_competitor_id === 49))
        .to.include({ category: null, source_category: null, timing: "34'01.67" });
      expect(results.find((result) => result.source_competitor_id === 14))
        .to.include({ category: 'M25', source_category: '25M' });
      expect(output.crawlerWarnings.join(' ')).to.match(/1500SL \(X\): 2 rows only in the event summary/);
    });

    it('gives a no-show its marker', async () => {
      const output = await crawl(boundary, boundaryUrl);
      const noShow = output.events[0].results.find((result) => result.source_competitor_id === 12);

      expect(noShow).to.include({ status: 'NP', timing: null, disqualified: false, ranking: null });
      expect(output.events[0].results.find((result) => result.source_competitor_id === 14)).not.to.have.property('status');
    });

    it('never copies the heat into heat_position', async () => {
      const results = (await crawl(boundary, boundaryUrl)).events[0].results;
      const brescia = new FicrCrawler(242, meetingUrl, { fetchImpl: fixtureFetch, maxRetries: 0 });
      const relays = (await brescia.crawlFromApi(brescia.parseMeetingUrl())).events.find((event) => event.relay).results;

      [...results, ...relays].forEach((result) => expect(result.heat_position).to.equal(null));
      expect(results.find((result) => result.source_competitor_id === 49).heat).to.equal(10);
    });

    it('keeps one result per competitor when two subcategories return it', async () => {
      const results = (await crawl(overlap, overlapUrl)).events[0].results;

      expect(results).to.have.lengthOf(2);
      expect(results.filter((result) => result.source_competitor_id === 469)).to.have.lengthOf(1);
      expect(results.find((result) => result.source_competitor_id === 469))
        .to.include({ category: 'M80', source_category: '80X' });
    });

    // A copy of a fixture with one result answer replaced (a summary missing a row, or empty).
    function withAnswer(data, key, rows) {
      const copy = JSON.parse(JSON.stringify(data));
      copy.results[key].data.results = rows;
      return copy;
    }

    it('keeps a row that only a subcategory returns and warns about it', async () => {
      const summary = overlap.results['AAX/1/*'].data.results.filter((row) => row.Conc !== 646);
      const output = await crawl(withAnswer(overlap, 'AAX/1/*', summary), overlapUrl);
      const results = output.events[0].results;

      expect(results).to.have.lengthOf(2);
      expect(results.find((result) => result.source_competitor_id === 646)).to.include({ category: 'M80', source_category: '80X' });
      expect(output.crawlerWarnings.join(' ')).to.match(/200DO \(X\): 1 rows only in the subcategories/);
    });

    it('takes the subcategory rows and warns when the event summary is empty', async () => {
      const output = await crawl(withAnswer(boundary, 'AAX/21/*', []), boundaryUrl);
      const results = output.events[0].results;

      expect(results.map((result) => result.source_competitor_id).sort()).to.deep.equal([14, 30]);
      expect(output.crawlerWarnings.join(' ')).to.match(/1500SL \(X\): the event summary is empty/);
    });

    it('warns when an individual event has no row at all', async () => {
      let data = withAnswer(boundary, 'AAX/21/*', []);
      Object.keys(data.results).filter((key) => key.startsWith('AAX/21/')).forEach((key) => { data = withAnswer(data, key, []); });
      const output = await crawl(data, boundaryUrl);

      expect(output.crawlerWarnings.join(' ')).to.match(/1500SL \(X\): no result/);
    });

    it('attaches the history laps to the result of the same competitor and adds no result', async () => {
      const results = (await crawl(boundary, boundaryUrl)).events[0].results;
      const laps = results.find((result) => result.source_competitor_id === 49).laps;

      expect(results).to.have.lengthOf(4);
      expect(laps).to.have.lengthOf(29);
      expect(laps[0]).to.include({ distance: '50m', timing: "1'03.82" });
    });
  });

  it('computes cumulative lap deltas', () => {
    expect(FicrCrawler.deltaTiming("1'10.27", '32.37')).to.equal('37.90');
    expect(FicrCrawler.deltaTiming('29.83', null)).to.equal('29.83');
  });
});
