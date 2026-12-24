const MicroplusCrawler = require('./microplus-crawler');
const MicroplusServicesCrawler = require('./microplus-services-crawler');
const { isServicesUrl } = require('./microplus-services-utils');

// The crawler for a /pull_results_microplus request (its query parameters), by the host of the meeting page: the new
// app (*.microplustimingservices.com, JSON files) or the old PHP pages (*.microplustiming.com, headless browser).
function microplusCrawlerFor(query) {
  const { season_id: seasonId, meeting_url: meetingUrl, target_event: targetEventTitle } = query;
  if (!isServicesUrl(meetingUrl)) return new MicroplusCrawler(seasonId, meetingUrl, targetEventTitle);

  return new MicroplusServicesCrawler(seasonId, meetingUrl, {
    targetEventTitle, nations: query.nations, poolLength: query.pool_length
  });
}

module.exports = microplusCrawlerFor;
