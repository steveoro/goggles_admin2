const { expect } = require('chai');
const fs = require('fs');
const os = require('os');
const path = require('path');
const CrawlUtil = require('../server/utility');

// crawler-status.json is the file the admin app reads to know whether a crawl is running. Only the crawler server
// writes it (CRAWLER_SERVER, set by server/index.js), or a run that points it elsewhere (CRAWLER_STATUS_PATH, the test
// suite): a script that loads a crawler by itself never leaves a fake "OK, running" status behind (19 Dec 2026).
describe('crawler status file writer', () => {
  let folder;
  let savedEnv;
  let savedCwd;

  beforeEach(() => {
    folder = fs.mkdtempSync(path.join(os.tmpdir(), 'crawler-status-writer-'));
    savedEnv = { path: process.env.CRAWLER_STATUS_PATH, server: process.env.CRAWLER_SERVER };
    savedCwd = process.cwd();
    delete process.env.CRAWLER_STATUS_PATH;
    delete process.env.CRAWLER_SERVER;
    process.chdir(folder);
  });

  afterEach(() => {
    process.chdir(savedCwd);
    if (savedEnv.path === undefined) delete process.env.CRAWLER_STATUS_PATH; else process.env.CRAWLER_STATUS_PATH = savedEnv.path;
    if (savedEnv.server === undefined) delete process.env.CRAWLER_SERVER; else process.env.CRAWLER_SERVER = savedEnv.server;
    fs.rmSync(folder, { recursive: true, force: true });
  });

  it('writes nothing outside the crawler server when no status path is given', () => {
    CrawlUtil.updateStatus('FICR athlete enrichment 4/4', 'OK, running', 4, 4);
    expect(fs.existsSync(path.join(folder, CrawlUtil.statusFilename))).to.equal(false);
  });

  it('writes the status file of the working folder in the crawler server', () => {
    process.env.CRAWLER_SERVER = '1';
    CrawlUtil.updateStatus('Done.', 'OK, done, idle');
    const status = JSON.parse(fs.readFileSync(path.join(folder, CrawlUtil.statusFilename), 'utf8'));
    expect(status).to.include({ status: 'OK, done, idle', detail: 'Done.' });
  });

  it('writes the given status path in any process', () => {
    const target = path.join(folder, 'elsewhere.json');
    process.env.CRAWLER_STATUS_PATH = target;
    CrawlUtil.updateStatus('Processing', 'OK, running', 1, 2);
    expect(JSON.parse(fs.readFileSync(target, 'utf8'))).to.include({ status: 'OK, running', progress: 1, total: 2 });
  });
});
