/*
 * Reads the JSON files of a meeting site of the new Microplus app (results.microplustimingservices.com/<Meeting>).
 * File names and fields: docs/crawler/microplus_services.md
 */
const fetch = require('node-fetch');
const { delay } = require('./ficr-crawler-utils');
const { HOST_PATTERN, SPORT_FOLDER } = require('./microplus-services-utils');

const USER_AGENT = 'Mozilla/5.0 (compatible; results-crawler)';
const DAY_SCHEDULE = 'SCH_D';
const utf8Decoder = new TextDecoder('utf-8', { fatal: true });
const windows1252Decoder = new TextDecoder('windows-1252');

class MicroplusServicesApiClient {
  constructor(baseUrl, { fetchImpl = fetch, maxRetries = 2, requestDelayMs = 300 } = {}) {
    this.baseUrl = baseUrl;
    this.fetchImpl = fetchImpl;
    this.maxRetries = maxRetries;
    this.requestDelayMs = requestDelayMs;
    this.dataUrl = null; // (set by #open)
  }

  // Finds the folder of the swimming files, on the same kind of host only.
  async open() {
    const config = await this.request(`${this.baseUrl}/assets/api_config.json`);
    const root = String(config?.EXPORT?.ROOTEXPORTLIVE || '');
    let host = '';
    try {
      host = new URL(root).hostname;
    } catch (error) {
      // (blank host: refused below)
    }
    if (!HOST_PATTERN.test(host)) throw new Error(`Unexpected data folder "${root}" in the site configuration`);
    this.dataUrl = `${root.replace(/\/+$/, '')}/${SPORT_FOLDER}`;
  }

  // The venues of the site; [] when the file cannot be read (only the pool and city names are lost).
  async loadVenues() {
    try {
      const config = await this.request(`${this.baseUrl}/assets/sports_config.json`);
      return Array.isArray(config?.Venues) ? config.Venues : [];
    } catch (error) {
      return [];
    }
  }

  // The programme of each day, in the site's order.
  async loadSchedules() {
    const index = await this.request(`${this.dataUrl}/contatori.JSON`);
    const files = (index?.contatori || []).filter((item) => item.cod === DAY_SCHEDULE).map((item) => item.nomefile);
    const schedules = [];
    for (const file of files) schedules.push(await this.request(`${this.dataUrl}/${encodeURIComponent(file)}`));
    return schedules;
  }

  // The results of a whole event (every heat, ranked by category). Name: "NU" + championship + event + "RIEP" + the
  // last two digits of the phase + " " + group.
  async loadSummary({ c0, c1, c2, c3 }) {
    return this.request(`${this.dataUrl}/${encodeURIComponent(`${SPORT_FOLDER}${c0}${c1}RIEP${String(c2).slice(1)} ${c3}.JSON`)}`);
  }

  async request(url) {
    let lastError;
    for (let attempt = 0; attempt <= this.maxRetries; attempt += 1) {
      try {
        if (this.requestDelayMs > 0) await delay(this.requestDelayMs);
        const response = await this.fetchImpl(url, { headers: { Accept: 'application/json', 'User-Agent': USER_AGENT } });
        if (!response.ok) throw new Error(`HTTP ${response.status} from ${url}`);
        return JSON.parse(this.decode(Buffer.from(await response.arrayBuffer())));
      } catch (error) {
        lastError = error;
        if (attempt < this.maxRetries) await delay(250 * (attempt + 1));
      }
    }
    throw lastError;
  }

  // The files are UTF-8, but a few hold single-byte characters. (Both decoders drop or keep nothing else: a BOM goes.)
  decode(bytes) {
    try {
      return utf8Decoder.decode(bytes);
    } catch (error) {
      return windows1252Decoder.decode(bytes);
    }
  }
}

module.exports = MicroplusServicesApiClient;
