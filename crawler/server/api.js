/*
 * API router middleware.
 *
 * Defines all the crawler server API endpoints.
 *
 * -- Note: --
 * Install all modules enlisted below with 'npm install <package-name> --save', except node.js itself:
 *  > sudo apt-get install nodejs
 */
const express = require("express");
const apiRouter = express.Router();

// Local modules:
const CrawlUtil = require('./utility') // Crawler utility functions
const CodeStamp = require('./code-stamp');
const CalendarCrawler = require('./calendar-crawler');
const ResultsCrawler = require('./results-crawler.js');
const microplusCrawlerFor = require('./microplus-crawler-for.js');
const FicrCrawler = require('./ficr-crawler.js');
const GoAndSwimCrawler = require('./goandswim-crawler.js');
//-----------------------------------------------------------------------------

apiRouter.get("/pull_calendar", (req, res) => {
  // DEBUG
  console.log('GET /pull_calendar');
  console.log('- season_id....:', req.query.season_id)
  console.log('- start_url....:', req.query.start_url)
  console.log('- sub_menu_type:', req.query.sub_menu_type)
  console.log('- year_text....:', req.query.year_text)
  const calCrawler = new CalendarCrawler(
    req.query.season_id, req.query.start_url,
    req.query.sub_menu_type, req.query.year_text
  );
  calCrawler.run();
  res.send(CrawlUtil.readStatus());
});

apiRouter.get("/pull_results", (req, res) => {
  // DEBUG
  console.log('GET /pull_results');
  console.log('- season_id:', req.query.season_id)
  console.log('- file_path:', req.query.file_path)
  console.log('- meeting_url:', req.query.meeting_url)
  console.log('- layout:', req.query.layout)

  const seasonId = req.query.season_id
  const filePath = req.query.file_path
  const meetingUrl = req.query.meeting_url
  const layout = req.query.layout

  if (!seasonId) {
    return res.status(400).json({ error: 'Missing season_id' })
  }

  if (meetingUrl) {
    // Direct single-meeting mode (layout 2 only):
    if (Number(layout) !== 2) {
      return res.status(400).json({ error: 'Direct meeting_url mode requires layout=2' })
    }
    if (filePath) {
      return res.status(400).json({ error: 'Cannot specify both file_path and meeting_url' })
    }
    const resCrawler = new ResultsCrawler(seasonId, null, layout, meetingUrl);
    resCrawler.run();
    return res.send(CrawlUtil.readStatus());
  }

  if (!filePath) {
    return res.status(400).json({ error: 'Missing file_path or meeting_url' })
  }

  const resCrawler = new ResultsCrawler(seasonId, filePath, layout);
  resCrawler.run();
  res.send(CrawlUtil.readStatus());
});

apiRouter.get("/pull_results_microplus", (req, res) => {
  const seasonId = req.query.season_id;
  const meetingUrl = req.query.meeting_url;
  const targetEventTitle = req.query.target_event;

  console.log('GET /pull_results_microplus');
  console.log(`- season_id: ${seasonId}`);
  console.log(`- meeting_url: ${meetingUrl}`);
  if (targetEventTitle) {
    console.log(`- target_event: ${targetEventTitle}`);
  }
  console.log(`- nations: ${req.query.nations}`);
  console.log(`- pool_length: ${req.query.pool_length}`);

  if ( !seasonId || !meetingUrl ) {
    return res.status(400).json({ error: 'Missing season_id or meeting_url' });
  }

  // Fire-and-forget: run() already records the failure in the status file (an uncaught rejection would stop the server).
  const crawler = microplusCrawlerFor(req.query);
  crawler.run().catch((error) => console.error(`[microplus-crawler] ${error.message}`));
  res.json(CrawlUtil.readStatus());
});

apiRouter.get("/pull_results_ficr", (req, res) => {
  const seasonId = req.query.season_id;
  const meetingUrl = req.query.meeting_url;
  const finEventId = CrawlUtil.finEventIdParam(req.query.fin_event_id); // (the board row of the crawl, optional)

  console.log('GET /pull_results_ficr');
  console.log(`- season_id: ${seasonId}`);
  console.log(`- meeting_url: ${meetingUrl}`);
  console.log(`- fin_event_id: ${finEventId}`);

  if (!seasonId || !meetingUrl) {
    return res.status(400).json({ error: 'Missing season_id or meeting_url' });
  }

  // Fire-and-forget: run() already records the failure in the status file (an uncaught rejection would stop the server).
  const crawler = new FicrCrawler(seasonId, meetingUrl, { finEventId });
  crawler.run().catch((error) => console.error(`[ficr-crawler] ${error.message}`));
  res.json(CrawlUtil.readStatus());
});

apiRouter.get("/pull_results_goandswim", (req, res) => {
  const seasonId = req.query.season_id;
  const meetingUrl = req.query.meeting_url;
  const finEventId = CrawlUtil.finEventIdParam(req.query.fin_event_id); // (the board row of the crawl, optional)

  console.log('GET /pull_results_goandswim');
  console.log(`- season_id: ${seasonId}`);
  console.log(`- meeting_url: ${meetingUrl}`);
  console.log(`- fin_event_id: ${finEventId}`);

  if (!seasonId || !meetingUrl) {
    return res.status(400).json({ error: 'Missing season_id or meeting_url' });
  }

  // Fire-and-forget: run() already records the failure in the status file.
  const crawler = new GoAndSwimCrawler(seasonId, meetingUrl, { finEventId });
  crawler.run().catch((error) => console.error(`[goandswim-crawler] ${error.message}`));
  res.json(CrawlUtil.readStatus());
});

apiRouter.get("/status", (_req, res) => {
  res.send(CrawlUtil.readStatus());
});

// The code this server loaded at its start against the files on disk now: { loaded, current, stale, started_at }.
// (A running server keeps the code of its start: the admin app asks before each crawl, CrawlerLauncher#ensure_current!.)
apiRouter.get("/code_stamp", (_req, res) => {
  res.json(CodeStamp.report());
});

// Stops this server, for the admin app to start a new one with the code on disk. Refused while a crawl runs.
apiRouter.post("/quit", (_req, res) => {
  const status = CrawlUtil.readStatus();
  if (CrawlUtil.crawlRunning(status)) {
    console.log(`POST /quit refused: a crawl is running (${status.status})`);
    return res.status(409).json({ error: 'A crawl is running', status });
  }

  console.log('POST /quit: stopping the crawler server');
  res.on('finish', () => apiRouter.quit());
  res.json({ quitting: true });
});

// (Replaced by the tests, which must not stop their own process.)
apiRouter.quit = () => process.exit(0);
//-----------------------------------------------------------------------------

// Export w/ overriding defaults:
module.exports = apiRouter;
