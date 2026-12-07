// Loaded by mocha before every test file (see the "test" script in package.json):
// the crawlers write their progress with CrawlUtil.updateStatus, and without this a test run
// overwrote crawler/crawler-status.json, the file the admin app reads, leaving a fake
// "OK, running" status behind. The status goes to a temp file instead.
const fs = require('fs');
const os = require('os');
const path = require('path');

const statusPath = path.join(os.tmpdir(), `crawler-status-test-${process.pid}.json`);
process.env.CRAWLER_STATUS_PATH = statusPath;

exports.mochaHooks = {
  afterAll() {
    fs.rmSync(statusPath, { force: true });
  }
};
