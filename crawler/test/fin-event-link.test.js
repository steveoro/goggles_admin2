const { expect } = require('chai');
const fs = require('fs');
const os = require('os');
const path = require('path');
const CrawlUtil = require('../server/utility');
const FicrCrawler = require('../server/ficr-crawler');
const GoAndSwimCrawler = require('../server/goandswim-crawler');

// A provider crawl (FICR, Go&Swim) started for a board row carries that row's FIN event id: it goes first in the LT4 as
// `_meta.fin_event_id`, and a re-crawl started without one keeps the id of the file it replaces.
describe('FIN event link of a provider crawl', () => {
  let folder;

  beforeEach(() => { folder = fs.mkdtempSync(path.join(os.tmpdir(), 'fin-link-')); });
  afterEach(() => { fs.rmSync(folder, { recursive: true, force: true }); });

  const output = () => ({ title: 'TROFEO', meetingURL: 'https://nuoto.ficr.it/x', events: [] });

  it('takes only digits as the FIN event id, without leading zeros', () => {
    expect(CrawlUtil.finEventIdParam('0150091')).to.equal('150091');
    expect(CrawlUtil.finEventIdParam(' 150091 ')).to.equal('150091');
    expect(CrawlUtil.finEventIdParam('15x')).to.equal(null);
    expect(CrawlUtil.finEventIdParam('')).to.equal(null);
    expect(CrawlUtil.finEventIdParam(undefined)).to.equal(null);
  });

  it('puts the id of the request first in the output', () => {
    const linked = CrawlUtil.withFinEventLink(output(), '150091', path.join(folder, 'new-lt4.json'));
    expect(Object.keys(linked)[0]).to.equal('_meta');
    expect(linked._meta).to.deep.equal({ fin_event_id: '150091' });
    expect(linked.title).to.equal('TROFEO');
  });

  it('keeps the link of the file a re-crawl replaces when the request has no id', () => {
    const file = path.join(folder, 'old-lt4.json');
    const link = { at: '2026-12-19T10:00:00Z', user_id: 1 };
    fs.writeFileSync(file, JSON.stringify({ title: 'OLD', _meta: { fin_event_id: '150091', fin_event_link: link, category_rule: 'year_of_birth' } }));

    const linked = CrawlUtil.withFinEventLink(output(), null, file);
    expect(linked._meta).to.deep.equal({ fin_event_id: '150091', fin_event_link: link });
  });

  it('leaves the output as it is with no id and no linked file to replace', () => {
    const file = path.join(folder, 'old-lt4.json');
    fs.writeFileSync(file, JSON.stringify({ title: 'OLD' }));

    expect(CrawlUtil.withFinEventLink(output(), null, file)).to.deep.equal(output());
    expect(CrawlUtil.withFinEventLink(output(), null, path.join(folder, 'none.json'))).to.deep.equal(output());
  });

  it('keeps the link of a crawl of the same meeting URL written under another name (new meeting name or date)', () => {
    const link = { at: '2026-12-19T10:00:00Z', user_id: 1 };
    fs.writeFileSync(path.join(folder, '2026-11-08-old-name-lt4.json'),
      JSON.stringify({ _meta: { fin_event_id: '150091', fin_event_link: link }, meetingURL: 'https://nuoto.ficr.it/x' }));
    fs.writeFileSync(path.join(folder, '2026-11-08-other-lt4.json'),
      JSON.stringify({ _meta: { fin_event_id: '150777' }, meetingURL: 'https://nuoto.ficr.it/other' }));

    const linked = CrawlUtil.withFinEventLink(output(), null, path.join(folder, '2026-11-09-new-name-lt4.json'));
    expect(linked._meta).to.deep.equal({ fin_event_id: '150091', fin_event_link: link });
  });

  it('takes no link from a crawl of another meeting URL', () => {
    fs.writeFileSync(path.join(folder, '2026-11-08-other-lt4.json'),
      JSON.stringify({ _meta: { fin_event_id: '150777' }, meetingURL: 'https://nuoto.ficr.it/other' }));

    expect(CrawlUtil.withFinEventLink(output(), null, path.join(folder, 'new-lt4.json'))).to.deep.equal(output());
  });

  // (0.20.46) the season folder holds every crawl of the season: only a file whose head names the URL is read in full
  describe('the scan of the season folder', () => {
    const big = (meetingURL, meta = { fin_event_id: '150777' }) =>
      JSON.stringify({ _meta: meta, meetingURL, events: Array.from({ length: 3000 }, (_, i) => ({ id: i, title: 'x'.repeat(40) })) });
    let fullReads;
    let original;

    beforeEach(() => {
      fullReads = [];
      original = fs.readFileSync;
      fs.readFileSync = (file, ...args) => { fullReads.push(path.basename(String(file))); return original(file, ...args); };
    });
    afterEach(() => { fs.readFileSync = original; });

    it('reads in full no crawl of another meeting', () => {
      fs.writeFileSync(path.join(folder, '2026-11-08-other-lt4.json'), big('https://nuoto.ficr.it/other'));
      fs.writeFileSync(path.join(folder, '2026-11-08-old-name-lt4.json'),
        JSON.stringify({ _meta: { fin_event_id: '150091' }, meetingURL: 'https://nuoto.ficr.it/x' }));
      const later = new Date(Date.now() + 60000);
      fs.utimesSync(path.join(folder, '2026-11-08-other-lt4.json'), later, later); // (the newest: scanned first)

      const linked = CrawlUtil.withFinEventLink(output(), null, path.join(folder, '2026-11-09-new-name-lt4.json'));
      expect(linked._meta).to.deep.equal({ fin_event_id: '150091' });
      expect(fullReads).not.to.include('2026-11-08-other-lt4.json');
    });

    it('still finds the meeting when the head cuts its meetingURL', () => {
      const prefix = JSON.stringify({ _meta: { fin_event_id: '150091', notes: '' } }).length;
      const meta = { fin_event_id: '150091', notes: 'n'.repeat(64 * 1024 - prefix - 12) };
      fs.writeFileSync(path.join(folder, '2026-11-08-old-name-lt4.json'), JSON.stringify({ _meta: meta, meetingURL: 'https://nuoto.ficr.it/x' }));

      const linked = CrawlUtil.withFinEventLink(output(), null, path.join(folder, '2026-11-09-new-name-lt4.json'));
      expect(linked._meta).to.deep.equal({ fin_event_id: '150091' });
    });

    it('still finds the meeting in a file whose head holds no meetingURL (a long _meta first)', () => {
      const meta = { fin_event_id: '150091', notes: 'n'.repeat(70000) };
      fs.writeFileSync(path.join(folder, '2026-11-08-old-name-lt4.json'), JSON.stringify({ _meta: meta, meetingURL: 'https://nuoto.ficr.it/x' }));

      const linked = CrawlUtil.withFinEventLink(output(), null, path.join(folder, '2026-11-09-new-name-lt4.json'));
      expect(linked._meta).to.deep.equal({ fin_event_id: '150091' });
    });
  });

  it("keeps the operator's link record when the request carries the same id, and drops it for another id", () => {
    const file = path.join(folder, 'old-lt4.json');
    const link = { at: '2026-12-19T10:00:00Z', user_id: 1 };
    fs.writeFileSync(file, JSON.stringify({ _meta: { fin_event_id: '150091', fin_event_link: link }, meetingURL: 'https://nuoto.ficr.it/x' }));

    expect(CrawlUtil.withFinEventLink(output(), '150091', file)._meta).to.deep.equal({ fin_event_id: '150091', fin_event_link: link });
    expect(CrawlUtil.withFinEventLink(output(), '150092', file)._meta).to.deep.equal({ fin_event_id: '150092' });
  });

  it('writes the linked output into results.new/<season> under the working folder (writeOutput)', () => {
    const cwd = process.cwd();
    fs.mkdirSync(path.join(folder, 'data', 'results.new'), { recursive: true });
    try {
      process.chdir(folder);
      [new FicrCrawler(262, 'https://nuoto.ficr.it/x', { finEventId: '150091' }),
        new GoAndSwimCrawler(262, 'https://risultati.goandswim.it/evento/x', { finEventId: '150091' })].forEach((crawler) => {
        const written = crawler.writeOutput({ meetingName: 'Trofeo Test', dates: '2026-11-08', meetingURL: 'https://x', events: [] });
        const data = JSON.parse(fs.readFileSync(written, 'utf8'));
        expect(path.relative(fs.realpathSync(folder), fs.realpathSync(path.dirname(written)))).to.equal(path.join('data', 'results.new', '262'));
        expect(path.basename(written)).to.match(/^2026-11-08-.*-lt4\.json$/);
        expect(Object.keys(data)[0]).to.equal('_meta');
        expect(data._meta).to.deep.equal({ fin_event_id: '150091' });
      });
    } finally {
      process.chdir(cwd);
    }
  });

  it('gives both crawlers the id of their options', () => {
    expect(new FicrCrawler(262, 'https://nuoto.ficr.it/x', { finEventId: '0150091' }).finEventId).to.equal('150091');
    expect(new GoAndSwimCrawler(262, 'https://risultati.goandswim.it/x', { finEventId: '150091' }).finEventId).to.equal('150091');
    expect(new FicrCrawler(262, 'https://nuoto.ficr.it/x').finEventId).to.equal(null);
  });
});
