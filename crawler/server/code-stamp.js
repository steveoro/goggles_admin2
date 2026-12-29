/*
 * The stamp of the crawler code.
 *
 * A running server keeps the code it loaded at its start, for days if nothing stops it. The stamp taken at the start
 * is compared with the stamp of the files on disk (GET /code_stamp): before each crawl the admin app restarts an idle
 * server left with older code (CrawlerLauncher#ensure_current!, Rails side).
 *
 * The stamp is the SHA-1 of the names and contents of what the server runs from: every *.js under server/ and the
 * package files. File dates don't count (a git checkout touches them), nor do data, tests, hidden or linked files.
 */
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const CRAWLER_DIR = path.join(__dirname, '..');
const CODE_FOLDER = 'server';
const PACKAGE_FILES = ['package.json', 'package-lock.json'];

/**
 * @param {String} root - the crawler folder
 * @param {String} folder - a folder of code, relative to the root
 * @returns {Array<String>} the *.js files of the folder, in depth, relative to the root
 */
function codeFiles(root, folder = CODE_FOLDER) {
  let entries;
  try {
    entries = fs.readdirSync(path.join(root, folder), { withFileTypes: true });
  } catch (_error) {
    return [];
  }
  return entries.filter((entry) => !entry.name.startsWith('.')).flatMap((entry) => {
    const relative = `${folder}/${entry.name}`;
    if (entry.isDirectory()) return codeFiles(root, relative);
    return entry.isFile() && entry.name.endsWith('.js') ? [relative] : [];
  });
}

/**
 * @param {String} root - the crawler folder
 * @returns {Array<String>} the files the stamp is made of, sorted
 */
function sourceFiles(root = CRAWLER_DIR) {
  return [...codeFiles(root), ...PACKAGE_FILES.filter((file) => fs.existsSync(path.join(root, file)))].sort();
}

/**
 * @param {String} root - the crawler folder
 * @returns {String} the stamp of the code on disk now (each file as its name, its size and its content)
 */
function codeStamp(root = CRAWLER_DIR) {
  const hash = crypto.createHash('sha1');
  sourceFiles(root).forEach((file) => {
    let content;
    try {
      content = fs.readFileSync(path.join(root, file));
    } catch (_error) { // (removed since the listing: the stamp differs from one that read it)
      hash.update(`${file}\0missing\0`);
      return;
    }
    hash.update(`${file}\0${content.length}\0`);
    hash.update(content);
  });
  return hash.digest('hex');
}

/**
 * Takes the stamp of the code now, to compare it later with the files on disk.
 *
 * @param {String} root - the crawler folder
 * @returns {Object} { loaded, startedAt, report() }; report() gives { loaded, current, stale, started_at }
 */
function track(root = CRAWLER_DIR) {
  const loaded = codeStamp(root);
  const startedAt = new Date().toISOString();
  return {
    loaded,
    startedAt,
    report() {
      const current = codeStamp(root);
      return { loaded, current, stale: current !== loaded, started_at: startedAt };
    }
  };
}

// The code of this process: taken when this module is first loaded (server/index.js loads it before anything else).
const server = track(CRAWLER_DIR);

module.exports = { codeStamp, sourceFiles, track, report: () => server.report() };
