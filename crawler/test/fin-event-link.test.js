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

  it('gives both crawlers the id of their options', () => {
    expect(new FicrCrawler(262, 'https://nuoto.ficr.it/x', { finEventId: '0150091' }).finEventId).to.equal('150091');
    expect(new GoAndSwimCrawler(262, 'https://risultati.goandswim.it/x', { finEventId: '150091' }).finEventId).to.equal('150091');
    expect(new FicrCrawler(262, 'https://nuoto.ficr.it/x').finEventId).to.equal(null);
  });
});
