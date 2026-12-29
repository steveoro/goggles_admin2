const { expect } = require('chai');
const express = require('express');
const fs = require('fs');
const apiRouter = require('../server/api');
const CrawlUtil = require('../server/utility');

// The two requests of the admin app's check before a crawl (CrawlerLauncher#ensure_current!): which code the server
// loaded, and the stop of a server left with older code. A crawl in progress is never stopped.
describe('crawler API: code stamp and quit', () => {
  let server;
  let base;
  let quits;
  let savedQuit;

  const statusStamp = (date) => date.toISOString().split('.')[0].replaceAll('-', '').replaceAll(':', '').replaceAll('T', '-');
  const writeStatus = (status, date = new Date()) => fs.writeFileSync(
    process.env.CRAWLER_STATUS_PATH, JSON.stringify({ timestamp: statusStamp(date), status, detail: 'x', progress: 0, total: 0 })
  );
  const minutesAgo = (minutes) => new Date(Date.now() - (minutes * 60000));

  before((done) => {
    const app = express();
    app.use(apiRouter);
    server = app.listen(0, 'localhost', () => {
      base = `http://localhost:${server.address().port}`;
      done();
    });
  });
  after((done) => {
    server.closeAllConnections();
    server.close(done);
  });
  beforeEach(() => {
    quits = 0;
    savedQuit = apiRouter.quit;
    apiRouter.quit = () => { quits += 1; };
  });
  afterEach(() => { apiRouter.quit = savedQuit; });

  it('GET /code_stamp tells the code loaded and the code on disk', async () => {
    const response = await fetch(`${base}/code_stamp`);
    expect(response.status).to.equal(200);
    const body = await response.json();
    expect(body).to.have.all.keys('loaded', 'current', 'stale', 'started_at');
    expect(body).to.include({ stale: false, current: body.loaded });
  });

  ['OK, idle', 'OK, done, idle', 'ERROR', 'DONE', 'no-file'].forEach((label) => {
    it(`POST /quit stops a server whose status is "${label}", after answering`, async () => {
      writeStatus(label);
      const response = await fetch(`${base}/quit`, { method: 'POST' });
      expect(response.status).to.equal(200);
      expect(await response.json()).to.deep.equal({ quitting: true });
      expect(quits).to.equal(1);
    });
  });

  ['OK, running', 'OK, processing 3/12'].forEach((label) => {
    it(`POST /quit is refused during a crawl ("${label}")`, async () => {
      writeStatus(label, minutesAgo(29));
      const response = await fetch(`${base}/quit`, { method: 'POST' });
      expect(response.status).to.equal(409);
      expect(await response.json()).to.include({ error: 'A crawl is running' });
      expect(quits).to.equal(0);
    });
  });

  // (As the admin app does, CrawlerClient::Status#busy?: a run that died without writing its last status.)
  it('POST /quit stops a server whose crawl has not moved for more than 30 minutes', async () => {
    writeStatus('OK, running', minutesAgo(31));
    const response = await fetch(`${base}/quit`, { method: 'POST' });
    expect(response.status).to.equal(200);
    expect(quits).to.equal(1);
  });

  it('stops nothing on a GET', async () => {
    CrawlUtil.updateStatus('Backend started, crawler idle', 'OK, idle');
    const response = await fetch(`${base}/quit`);
    expect(response.status).to.equal(404);
    expect(quits).to.equal(0);
  });
});
