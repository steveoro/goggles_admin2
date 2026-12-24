/*
 * Pure helpers for the crawler of the new Microplus app (results.microplustimingservices.com).
 */
const { clean, deltaTiming, formatTiming, timingToHundredths } = require('./ficr-crawler-utils');
const { normalizeAthleteName, relayCategory } = require('./goandswim-crawler-utils');

const HOST_PATTERN = /^[\w-]+\.microplustimingservices\.com$/i;
const SPORT_ID = '1'; // (swimming in the page addresses: /#/<page>/1/...)
const SPORT_FOLDER = 'NU';
const STROKES = { 'STILE LIBERO': 'SL', DORSO: 'DO', RANA: 'RA', FARFALLA: 'FA', MISTI: 'MI' };
const ENTITIES = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
// The site cuts a complete name at this length.
const NAME_LIMIT = 24;
const REACTION_LABEL = 'R.T.';
const FINISH_LABEL = 'FINISH';

function parsedUrl(url) {
  try {
    return new URL(String(url || ''));
  } catch (error) {
    return null;
  }
}

// True for a page of the new app (the old one, *.microplustiming.com, has its own crawler).
function isServicesUrl(url) {
  return HOST_PATTERN.test(parsedUrl(url)?.hostname || '');
}

// Any page of a meeting site → its base address, without a final slash.
function parseMeetingUrl(meetingUrl) {
  if (!isServicesUrl(meetingUrl)) throw new Error('meeting_url must be a page of *.microplustimingservices.com');
  const url = parsedUrl(meetingUrl);
  const folder = url.pathname.split('/').filter(Boolean)[0];
  if (!folder || /\.html?$/i.test(folder)) throw new Error('meeting_url has no meeting: expected https://results.microplustimingservices.com/<Meeting>/...');
  const sport = url.hash.replace(/^#/, '').split('/').filter(Boolean)[1];
  if (/^\d+$/.test(sport || '') && sport !== SPORT_ID) throw new Error('Only the swimming pages of the site are supported (.../1/...)');
  return `https://${url.hostname}/${folder}`;
}

// One pass, so that an escaped entity is decoded once.
function cleanText(value) {
  return clean(clean(value).replace(/&(?:#(\d+)|#x([0-9a-f]+)|([a-z]+));/gi, (match, decimal, hexadecimal, name) => {
    if (name) return ENTITIES[name.toLowerCase()] ?? match;
    return String.fromCodePoint(decimal ? Number(decimal) : parseInt(hexadecimal, 16));
  }));
}

// "1:12.62" → "1'12.62"; null when it is no time.
function convertTiming(value) {
  const match = clean(value).match(/^(?:(\d{1,3}):)?(\d{1,2})\.(\d{2})$/);
  if (!match || (match[1] && Number(match[2]) > 59)) return null;
  const hundredths = (Number(match[1] || 0) * 60 + Number(match[2])) * 100 + Number(match[3]);
  return hundredths > 0 ? formatTiming(hundredths) : null;
}

// "4x50m Misti X", "800m Stile Libero F" → the event fields of the LT4.
function eventDefinition(title) {
  const text = cleanText(title);
  const match = text.match(/^(?:(\d+)\s*x\s*)?(\d+)\s*m\s+(.+?)\s+([FMX])$/i);
  const stroke = STROKES[match?.[3].toUpperCase()];
  if (!stroke) throw new Error(`Unknown event title "${text}"`);
  const legCount = match[1] ? Number(match[1]) : null;
  const legLength = Number(match[2]);
  const eventLength = legCount ? `${legCount}X${legLength}` : String(legLength);
  return {
    eventCode: `${eventLength}${stroke}`,
    eventGender: match[4].toUpperCase(),
    eventLength,
    eventStroke: stroke,
    eventDescription: `${eventLength}m ${match[3]}`,
    relay: legCount !== null,
    legLength,
    legCount
  };
}

// "50-54" → "M50"; the swimmers of 100 years or more share one code.
function individualCategory(value) {
  const start = clean(value).match(/^(\d{2,3})\s*[-+]/)?.[1];
  if (!start) return clean(value) || null;
  return Number(start) >= 100 ? 'MA0' : `M${start}`;
}

// "120-159" as it is; "80+" (a team with a swimmer under 25) → "80-99".
function relayCategoryCode(value) {
  const open = clean(value).match(/^(\d{2,3})\s*\+$/);
  return relayCategory(value, open ? `M${open[1]}` : value);
}

// The values of a row by their column label ("R.T.", "50m", ..., "FINISH").
function labelledSplits(row, labels) {
  return new Map(labels.map((label, index) => [clean(label).toUpperCase(), clean(row.MemFields?.[index]?.V)]));
}

// Individual laps (cumulative times, the final one excluded); a missing split is left out.
function buildLaps(splits) {
  const laps = [];
  splits.forEach((value, label) => {
    const timing = convertTiming(value);
    if (!/^\d+M$/.test(label) || !timing) return;
    laps.push({ distance: label.toLowerCase(), timing, delta: deltaTiming(timing, laps[laps.length - 1]?.timing), position: null });
  });
  return laps;
}

function increasing(timings) {
  const values = timings.map(timingToHundredths);
  return values.every((value, index) => index === 0 || value > values[index - 1]);
}

module.exports = {
  FINISH_LABEL,
  HOST_PATTERN,
  NAME_LIMIT,
  REACTION_LABEL,
  SPORT_FOLDER,
  buildLaps,
  cleanText,
  convertTiming,
  eventDefinition,
  increasing,
  individualCategory,
  isServicesUrl,
  labelledSplits,
  normalizeName: (value) => normalizeAthleteName(cleanText(value)),
  parseMeetingUrl,
  relayCategoryCode
};
