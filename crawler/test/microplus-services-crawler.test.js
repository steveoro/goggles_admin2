const fs = require('fs');
const path = require('path');
const { expect } = require('chai');
const MicroplusServicesCrawler = require('../server/microplus-services-crawler');
const MpsUtil = require('../server/microplus-services-utils');
const MicroplusCrawler = require('../server/microplus-crawler');
const microplusCrawlerFor = require('../server/microplus-crawler-for');
const { fixture, fixtureFetch } = require('./support/microplus-services-fixture-fetch');

const MEETING_URL = 'https://results.microplustimingservices.com/MasterSamorin2026/#/schedule-bydate-json/1/*';
const EXPORT = 'assets/export/samorin/NU/';
const clone = (value) => JSON.parse(JSON.stringify(value));

// The crawler on top of the captured files (no network, no delay).
function fixtureCrawler({ files = {}, ...options } = {}) {
  return new MicroplusServicesCrawler(253, MEETING_URL, {
    fetchImpl: fixtureFetch(files), requestDelayMs: 0, maxRetries: 0, nations: 'ITA,SMR', poolLength: '50', ...options
  });
}

const eventOf = (output, code, gender) => output.events.find((event) => event.eventCode === code && event.eventGender === gender);
const resultOf = (event, text) => event.results.find((result) => (result.swimmer || result.relay_name).includes(text));

async function failure(promise) {
  try {
    await promise;
  } catch (error) {
    return error.message;
  }
  return null;
}

describe('Microplus services utils', () => {
  describe('isServicesUrl', () => {
    it('is true only for the new Microplus sites', () => {
      expect(MpsUtil.isServicesUrl(MEETING_URL)).to.equal(true);
      expect(MpsUtil.isServicesUrl('https://fin2025.microplustiming.com/indexRiccione2025_web.php')).to.equal(false);
      expect(MpsUtil.isServicesUrl('https://example.com/?u=results.microplustimingservices.com')).to.equal(false);
      expect(MpsUtil.isServicesUrl('https://microplustimingservices.com.example.com/Meeting')).to.equal(false);
      expect(MpsUtil.isServicesUrl('')).to.equal(false);
    });
  });

  describe('parseMeetingUrl', () => {
    const base = 'https://results.microplustimingservices.com/MasterSamorin2026';

    it('gives the site of the meeting, whatever its page', () => {
      expect(MpsUtil.parseMeetingUrl(MEETING_URL)).to.equal(base);
      expect(MpsUtil.parseMeetingUrl(`${base}/`)).to.equal(base);
      expect(MpsUtil.parseMeetingUrl(`${base}/index.html#/home`)).to.equal(base);
    });

    it('refuses another sport, a page without a meeting and another host', () => {
      expect(() => MpsUtil.parseMeetingUrl(`${base}/#/schedule-bydate-json/5/*`)).to.throw(/swimming/i);
      expect(() => MpsUtil.parseMeetingUrl('https://results.microplustimingservices.com/')).to.throw(/meeting/i);
      expect(() => MpsUtil.parseMeetingUrl('https://example.com/MasterSamorin2026/')).to.throw(/microplustimingservices/);
    });
  });

  it('decodes the HTML entities of a text', () => {
    expect(MpsUtil.cleanText('ACQUARE&#39; FRANCIACORTA  ASD ')).to.equal("ACQUARE' FRANCIACORTA ASD");
    expect(MpsUtil.cleanText('SWIM&amp;CARE')).to.equal('SWIM&CARE');
    expect(MpsUtil.cleanText('R&#233;capitulatif &#x27;A&#x27; &quot;B&quot;')).to.equal("Récapitulatif 'A' \"B\"");
    expect(MpsUtil.cleanText('&amp;#39;')).to.equal('&#39;');
    expect(MpsUtil.cleanText(null)).to.equal('');
  });

  it('converts the times', () => {
    expect(MpsUtil.convertTiming('33.84')).to.equal('33.84');
    expect(MpsUtil.convertTiming('1:12.62')).to.equal("1'12.62");
    expect(MpsUtil.convertTiming('12:01.84')).to.equal("12'01.84");
    ['', null, 'DNS', '0.00', '1:75.00'].forEach((value) => expect(MpsUtil.convertTiming(value), String(value)).to.equal(null));
  });

  describe('eventDefinition', () => {
    it('reads the Italian title of an individual event', () => {
      expect(MpsUtil.eventDefinition('800m Stile Libero F')).to.include(
        { eventCode: '800SL', eventGender: 'F', eventLength: '800', eventStroke: 'SL', relay: false }
      );
      expect(MpsUtil.eventDefinition('400m Misti M')).to.include({ eventCode: '400MI', eventGender: 'M' });
    });

    it('reads the title of a relay', () => {
      expect(MpsUtil.eventDefinition('4x50m Misti X')).to.include(
        { eventCode: '4X50MI', eventGender: 'X', eventLength: '4X50', eventStroke: 'MI', relay: true, legLength: 50, legCount: 4 }
      );
    });

    it('fails on a title it cannot read (its results would be lost)', () => {
      expect(() => MpsUtil.eventDefinition('Staffetta a sorpresa')).to.throw(/Staffetta a sorpresa/);
    });
  });

  it('gives the season code of a category', () => {
    expect(MpsUtil.individualCategory('50-54')).to.equal('M50');
    expect(MpsUtil.individualCategory('20-24')).to.equal('M20');
    expect(MpsUtil.individualCategory('100-104')).to.equal('MA0');
    expect(MpsUtil.individualCategory('')).to.equal(null);
    expect(MpsUtil.relayCategoryCode('120-159')).to.equal('120-159');
    expect(MpsUtil.relayCategoryCode('80+')).to.equal('80-99');
    expect(MpsUtil.relayCategoryCode('')).to.equal(null);
  });
});

describe('microplusCrawlerFor (the request of /pull_results_microplus)', () => {
  it('gives a page of the new app its crawler, with the nations and the pool length', () => {
    const crawler = microplusCrawlerFor({
      season_id: '253', meeting_url: MEETING_URL, target_event: '50m', nations: 'ITA,SMR', pool_length: '50'
    });
    expect(crawler).to.be.instanceOf(MicroplusServicesCrawler);
    expect(crawler).to.include({ seasonId: '253', meetingUrl: MEETING_URL, targetEventTitle: '50m', poolLength: '50' });
    expect(crawler.nations).to.deep.equal(['ITA', 'SMR']);
  });

  it('gives an old page the browser crawler', () => {
    const url = 'https://fin2025.microplustiming.com/indexRiccione2025_web.php';
    const crawler = microplusCrawlerFor({ season_id: '242', meeting_url: url, target_event: '200 Misti' });
    expect(crawler).to.be.instanceOf(MicroplusCrawler);
    expect(crawler).to.include({ seasonId: '242', meetingUrl: url, targetEventTitle: '200 Misti' });
  });
});

describe('MicroplusServicesCrawler', () => {
  let output;
  before(async () => { output = await fixtureCrawler().crawlFromApi(); });

  describe('the meeting', () => {
    it('has the header of the site and the pool length of the request', () => {
      expect(output).to.include({
        layoutType: 4, seasonId: 253, meetingURL: MEETING_URL, competitionType: 'Master',
        title: 'European Aquatics Masters Championships 2026', meetingName: 'European Aquatics Masters Championships 2026',
        place: 'Šamorín', cityName: 'Šamorín', venueName: 'x-bionic sphere', poolLength: '50',
        dates: '2026-08-20,2026-08-21,2026-08-22'
      });
    });

    it('has one session per day, each event on its first day', () => {
      expect(output.manifestSessions).to.deep.equal([
        { session_order: 1, date: '2026-08-20' }, { session_order: 2, date: '2026-08-21' }, { session_order: 3, date: '2026-08-22' }
      ]);
      expect(output.events.map((event) => [event.eventCode, event.eventGender, event.sessionOrder, event.eventOrder])).to.deep.equal([
        ['400MI', 'M', 1, 1], ['50SL', 'F', 2, 1], ['4X50MI', 'F', 3, 1], ['4X50SL', 'X', 3, 2], ['4X50MI', 'M', 3, 3]
      ]);
    });

    it('reads the file of an event swum over two days once', async () => {
      const crawler = fixtureCrawler();
      await crawler.crawlFromApi();
      const files = crawler.apiClient.fetchImpl.requested.filter((name) => name.includes('NUMAS116RIEP'));
      expect(files).to.deep.equal([`${EXPORT}NUMAS116RIEP07 001.JSON`]);
    });
  });

  describe('the nations of the request', () => {
    it('keeps their rows only, by the club code when the nation is blank', () => {
      expect(eventOf(output, '50SL', 'F').results.map((result) => result.swimmer)).to.deep.equal([
        "F|CAS'|Agata|1956|SWIM&CARE ASD",
        'F|BATTAGLIA|Maria Cristina|1969|ASD DLF NUOTO LIVORNO',
        'F|SABATINO|Marina|1957|TERGESTE NUOTO ALTURA ASD',
        'F|MESSINEO|Martina|2003|PAVIA NUOTO ASD',
        'F|CONCHIGLIA|Sabina|1973|SAN MARINO MASTER',
        "F|CASÀ|Aurora|1979|ACQUARE' FRANCIACORTA ASD"
      ]);
      expect(output._meta.crawl).to.deep.equal({ nations: ['ITA', 'SMR'], rows_read: 18, rows_kept: 14 });
    });

    it('lists no swimmer and no team of the other rows', () => {
      expect(Object.keys(output.swimmers).filter((key) => /FUMANTI|MELEGATTI|CANTALAMESSA|ESPOSITO/.test(key))).to.deep.equal([]);
      expect(output.teams).to.not.have.any.keys('SC WIKING HERNE 1921', 'CN CADIZ', 'NAB003');
    });

    it('keeps every row when the request names none', async () => {
      const everyone = await fixtureCrawler({ nations: undefined }).crawlFromApi();
      expect(everyone._meta.crawl).to.deep.equal({ nations: [], rows_read: 18, rows_kept: 18 });
      expect(Object.values(everyone.swimmers).map((swimmer) => swimmer.firstName)).to.include('M¦ Isabella'); // (windows-1252 file)
    });

    it('fails when no row is of them (a wrong season or meeting, not an empty file)', async () => {
      expect(await failure(fixtureCrawler({ nations: 'FRA' }).crawlFromApi())).to.match(/FRA/);
    });
  });

  describe('an individual result', () => {
    it('has the official place, the time, the heat and the reaction time', () => {
      expect(resultOf(eventOf(output, '50SL', 'F'), "CAS'")).to.deep.include({
        ranking: 3, timing: '33.84', category: 'M70', gender: 'F', heat: 4, lane: 3, heat_position: 3, reaction_time: '0.81',
        disqualified: false, nation: 'ITA', team: 'SWIM&CARE ASD', laps: []
      });
      expect(output.swimmers["F|CAS'|Agata|1956|SWIM&CARE ASD"]).to.deep.include(
        { lastName: "CAS'", firstName: 'Agata', complete_name: "CAS' Agata", gender: 'F', year: 1956, team: 'SWIM&CARE ASD' }
      );
      expect(output.teams['SWIM&CARE ASD']).to.deep.equal({ name: 'SWIM&CARE ASD' });
    });

    it('has a lap every 50 m, the final time excluded', () => {
      const { laps, timing } = resultOf(eventOf(output, '400MI', 'M'), 'PERPIGLIA');
      expect(timing).to.equal("5'27.84");
      expect(laps.map((lap) => lap.distance)).to.deep.equal(['50m', '100m', '150m', '200m', '250m', '300m', '350m']);
      expect(laps[1]).to.deep.equal({ distance: '100m', timing: "1'12.62", delta: '38.79', position: null });
    });

    it('leaves a missing split out and keeps the others', () => {
      const { laps } = resultOf(eventOf(output, '400MI', 'M'), 'SANGIACOMO');
      expect(laps.map((lap) => lap.distance)).to.deep.equal(['50m', '100m', '200m', '250m', '300m', '350m']);
      expect(laps[2]).to.include({ timing: "2'41.19", delta: "1'28.35" });
    });

    it('beyond the time limit (NT) keeps the time swum and its laps, unranked', () => {
      const short = resultOf(eventOf(output, '50SL', 'F'), 'SABATINO');
      expect(short).to.include({ timing: '50.21', ranking: null, status: 'NT', out_of_race: true, disqualified: false });
      const long = resultOf(eventOf(output, '400MI', 'M'), 'FINOCCHIARO');
      expect(long).to.include({ timing: "7'46.29", ranking: null, status: 'NT', out_of_race: true, lane: 0 });
      expect(long.laps).to.have.length(7);
    });

    it('not started (DNS) has no time and is not disqualified', () => {
      const result = resultOf(eventOf(output, '50SL', 'F'), 'MESSINEO');
      expect(result).to.include({ timing: null, ranking: null, status: 'DNS', disqualified: false });
      expect(result).to.not.have.any.keys('out_of_race', 'disqualification_notes');
    });

    it('disqualified has the reason, no time and no laps', () => {
      const result = resultOf(eventOf(output, '400MI', 'M'), 'PIERVINCENTI');
      expect(result).to.deep.include({
        timing: null, ranking: null, disqualified: true, disqualification_notes: 'Leg movements not always simultaneous', laps: []
      });
    });

    it('without a time and with a marker it does not know is kept, with a warning', async () => {
      const file = `${EXPORT}NUMAS001RIEP07 001.JSON`;
      const changed = clone(fixture.files[file]);
      const row = changed.data.find((item) => item.PlaSurname === 'MESSINEO');
      Object.assign(row, { PlaCls: 'ABS', MemPrest: 'ABS', MemRComment: '' });
      const other = await fixtureCrawler({ files: { [file]: changed } }).crawlFromApi();
      expect(resultOf(eventOf(other, '50SL', 'F'), 'MESSINEO')).to.include({ timing: null, status: 'ABS', disqualified: false });
      expect(other.crawlerWarnings.filter((text) => /ABS.*MESSINEO|MESSINEO.*ABS/.test(text))).to.have.length(1);
    });
  });

  describe('a relay', () => {
    it('has a leg per swimmer, with its time', () => {
      const relay = resultOf(eventOf(output, '4X50SL', 'X'), 'RONCADE');
      expect(relay).to.deep.include({
        relay: true, ranking: 17, timing: "2'27.29", category: '160-199', gender: 'X', team: 'RONCADE NUOTO SSD ARL', disqualified: false
      });
      expect(relay.laps.map((lap) => lap.distance)).to.deep.equal(['50m', '100m', '150m', '200m']);
      expect(relay.laps[0]).to.deep.equal({ distance: '50m', delta: '39.17', swimmer: 'F|LONGO|Silvia|1981|RONCADE NUOTO SSD ARL' });
    });

    it('gives "80+" the code of the season', () => {
      expect(resultOf(eventOf(output, '4X50SL', 'X'), 'PAVIA').category).to.equal('80-99');
    });

    it('deduces the gender of the mixed swimmers from the other relays, then from two men and two women', () => {
      const genders = (name) => resultOf(eventOf(output, '4X50SL', 'X'), name).laps.map((lap) => lap.swimmer.split('|').slice(0, 2).join(' '));
      expect(genders('RONCADE')).to.deep.equal(['F LONGO', 'F ADAMO', 'M SEGONI', 'M MANZARI']); // (men known from the men's relay)
      expect(genders('PAVIA')).to.deep.equal(['M CORTI', 'M FERRERO', 'F RICCARDI', 'F PICCOLO']); // (women from the women's)
    });

    it('leaves a gender nothing tells blank, with a warning', async () => {
      const files = Object.fromEntries(['118', '018'].map((code) => {
        const name = `${EXPORT}NUMAS${code}RIEP07 001.JSON`;
        return [name, { ...clone(fixture.files[name]), data: [] }];
      }));
      const other = await fixtureCrawler({ files }).crawlFromApi();
      expect(resultOf(eventOf(other, '4X50SL', 'X'), 'RONCADE').laps[0].swimmer).to.equal('|LONGO|Silvia|1981|RONCADE NUOTO SSD ARL');
      expect(other.swimmers['|LONGO|Silvia|1981|RONCADE NUOTO SSD ARL'].gender).to.equal(null);
      expect(other.crawlerWarnings.filter((text) => /gender/i.test(text) && /LONGO Silvia/.test(text))).to.have.length(1);
    });

    it("of men or women gives its swimmers the gender of the event, even without the site's code", async () => {
      const name = `${EXPORT}NUMAS118RIEP07 001.JSON`;
      const changed = clone(fixture.files[name]);
      changed.data[0].Players[0].PlaCod = '';
      const other = await fixtureCrawler({ files: { [name]: changed } }).crawlFromApi();
      expect(resultOf(eventOf(other, '4X50MI', 'M'), 'RONCADE').laps[0].swimmer).to.match(/^M\|PARENTE\|/);
    });

    it('not started keeps its swimmers without a time', () => {
      const relay = resultOf(eventOf(output, '4X50MI', 'F'), 'PAVIA');
      expect(relay).to.include({ timing: null, ranking: null, status: 'DNS', disqualified: false });
      expect(relay.laps.map((lap) => [lap.delta, lap.swimmer.split('|')[1]])).to.deep.equal(
        [['', 'RICCARDI'], ['', 'SPINOSA'], ['', 'PICCOLO'], ['', 'GATTARI']]
      );
    });
  });

  it('warns once about a name the site may have cut', () => {
    expect(output.crawlerWarnings.filter((text) => /BATTAGLIA Maria Cristina/.test(text))).to.have.length(1);
    expect(output.crawlerWarnings).to.have.length(1);
  });

  // spec/strategies/import/phase5_populator_microplus_services_spec.rb (Rails) takes this file through Data-Fix. To rewrite it after
  // a wanted change: WRITE_LT4_FIXTURE=1 npm test
  it('is the source file the Rails specs import', () => {
    const file = path.resolve(__dirname, '../../spec/fixtures/data_fix/microplus_services-lt4.json');
    if (process.env.WRITE_LT4_FIXTURE) fs.writeFileSync(file, `${JSON.stringify(output, null, 2)}\n`);
    expect(JSON.parse(fs.readFileSync(file, 'utf8'))).to.deep.equal(output);
  });

  it('names the file after the first day and the meeting', () => {
    expect(fixtureCrawler().outputFilename(output)).to.equal('2026-08-20-European_Aquatics_Masters_Championships_2026-lt4.json');
  });

  it('crawls only the events matching the title filter', async () => {
    const other = await fixtureCrawler({ targetEventTitle: '400m misti' }).crawlFromApi();
    expect(other.events.map((event) => event.eventCode)).to.deep.equal(['400MI']);
    expect(await failure(fixtureCrawler({ targetEventTitle: '1500m' }).crawlFromApi())).to.match(/1500m/);
  });

  // (The old Microplus pages print "50 m Stile Libero", this site "50m Stile Libero": a filter typed either way matches.)
  it('matches the title filter whatever its spaces and case', async () => {
    const spaced = await fixtureCrawler({ targetEventTitle: ' 50 m  freestyle ' }).crawlFromApi();
    expect(spaced.events.map((event) => event.eventCode)).to.deep.equal(['50SL', '4X50SL']); // (a relay title holds it too)
    const relays = await fixtureCrawler({ targetEventTitle: '4 x 50 m misti' }).crawlFromApi();
    expect(relays.events.map((event) => `${event.eventCode} ${event.eventGender}`)).to.deep.equal(['4X50MI F', '4X50MI M']);
  });

  describe('what it cannot read', () => {
    it('fails when the results of an event are missing, naming it', async () => {
      const files = { [`${EXPORT}NUMAS001RIEP07 001.JSON`]: null };
      expect(await failure(fixtureCrawler({ files }).crawlFromApi())).to.match(/50m Stile Libero F.*404/);
    });

    it('skips an event without published results, with a warning', async () => {
      const name = `${EXPORT}ScheduleByDate_4.JSON`;
      const schedule = clone(fixture.files[name]);
      schedule.e.find((event) => event.c1 === '001').tab = [];
      const other = await fixtureCrawler({ files: { [name]: schedule } }).crawlFromApi();
      expect(eventOf(other, '50SL', 'F')).to.equal(undefined);
      expect(other.crawlerWarnings.some((text) => /50m Stile Libero F/.test(text))).to.equal(true);
    });

    it('refuses a data folder on another host', async () => {
      const config = clone(fixture.files['assets/api_config.json']);
      config.EXPORT.ROOTEXPORTLIVE = 'https://example.com/export/';
      expect(await failure(fixtureCrawler({ files: { 'assets/api_config.json': config } }).crawlFromApi())).to.match(/example\.com/);
    });

    it('goes on without the venue, which the operator can type in Step 1', async () => {
      const other = await fixtureCrawler({ files: { 'assets/sports_config.json': null } }).crawlFromApi();
      expect(other).to.include({ venueName: '', cityName: '', place: 'Samorin' });
    });
  });
});
