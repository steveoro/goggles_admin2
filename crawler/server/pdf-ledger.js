/*
 * Download ledger of the result PDFs: 'data/pdfs/<season>/downloads.json'.
 *
 * The FIN calendar page names a meeting differently from one crawl to the next, so the same result PDF used to end up
 * in the PDFs folder under two names. Each download goes to '<target>.part' first; its SHA-256 is compared with the
 * ledger and:
 *
 *   - same name, same content    => the '.part' is dropped, the entry stays as it is ('downloadedAt' is NOT refreshed;
 *                                   only the fields still null in the entry are filled);
 *   - same name, other content   => the PDF was republished: the file is replaced and the entry updated;
 *   - other name, known content  => the '.part' is dropped and the new name is recorded in the 'aliases' of the entry
 *                                   whose file still exists (no second copy);
 *   - known content, archived    => (no copy left in the folder) the content equals a PDF archived to
 *                                   'pdfs.done/<season>' (the admin's Archive button or clean-up): the '.part' is dropped
 *                                   and the name, when different, is recorded in the 'aliases' of the 'archived' entry;
 *   - new name, new content      => the '.part' becomes the file, a new entry is written.
 *
 * Format (version 1, read by the Rails side, PdfResults::SourceLink):
 *   { "version": 1,
 *     "files": { "<file>.pdf": { "sha256", "url", "meetingURL", "meetingName", "downloadedAt", "aliases": [] } },
 *     "archived": { "<file>.pdf": { "sha256", "size", "mtimeMs", "aliases": [] } } }
 *
 * 'archived' (0.20.18, optional) mirrors the PDFs of the sibling 'pdfs.done/<season>' folder and is kept by this module
 * alone (the Rails side never writes it): each PDF there is hashed once and again when its size or mtime changes; an
 * entry whose file is gone (moved back, removed) is dropped. Only a 'pdfs/<season>' folder has one.
 *
 * The PDFs already in the folder take part in the comparison: the missing entries are built lazily by hashing them
 * (url, meetingURL and meetingName null, downloadedAt = the file mtime). The ledger is written atomically (temp +
 * rename); a corrupt one is kept as 'downloads.json.bad' and a new one is started.
 *
 * No network access here: the actual download is a function given by the caller.
 */
const Fs = require('fs')
const Path = require('path')
const Crypto = require('crypto')

const LEDGER_FILENAME = 'downloads.json'
const LEDGER_VERSION = 1
//-----------------------------------------------------------------------------

/**
 * @param {String} filePath absolute pathname of an existing file
 * @returns {String} the SHA-256 digest (hex) of its content
 */
function sha256File(filePath) {
  return Crypto.createHash('sha256').update(Fs.readFileSync(filePath)).digest('hex')
}

function emptyLedger() {
  return { version: LEDGER_VERSION, files: {} }
}

function isPlainObject(value) {
  return Boolean(value) && typeof value === 'object' && !Array.isArray(value)
}

function isValidLedger(data) {
  return isPlainObject(data) && isPlainObject(data.files) && (data.archived === undefined || isPlainObject(data.archived))
}

/**
 * Reads the ledger of a PDF folder. A missing file gives a new ledger; a corrupt one is renamed to
 * 'downloads.json.bad' (overwriting an older '.bad') and a new ledger is returned.
 *
 * @param {String} dir the 'pdfs/<season>' folder
 * @returns {{ledger: Object, existed: boolean}}
 */
function readLedger(dir) {
  const ledgerPath = Path.join(dir, LEDGER_FILENAME)
  if (!Fs.existsSync(ledgerPath)) return { ledger: emptyLedger(), existed: false }

  try {
    const data = JSON.parse(Fs.readFileSync(ledgerPath, 'utf8'))
    if (!isValidLedger(data)) throw new Error('unexpected ledger structure')
    return { ledger: data, existed: true }
  } catch (err) {
    console.error(`   *WARNING* corrupt download ledger '${ledgerPath}' (${err.message}): kept as '${LEDGER_FILENAME}.bad'`)
    Fs.renameSync(ledgerPath, `${ledgerPath}.bad`)
    return { ledger: emptyLedger(), existed: false }
  }
}

/**
 * Writes the ledger atomically (temp file + rename).
 */
function writeLedger(dir, ledger) {
  const ledgerPath = Path.join(dir, LEDGER_FILENAME)
  const tmpPath = `${ledgerPath}.tmp-${process.pid}`
  Fs.writeFileSync(tmpPath, JSON.stringify(ledger, null, 2) + '\n')
  Fs.renameSync(tmpPath, ledgerPath)
}

/**
 * Adds an entry (hash of the file) for every PDF of the folder that is neither in the ledger nor one of its aliases.
 * @returns {boolean} true when the ledger changed
 */
function syncFolder(dir, ledger) {
  let changed = false
  const known = new Set(Object.keys(ledger.files))
  Object.values(ledger.files).forEach(entry => (entry.aliases || []).forEach(alias => known.add(alias)))

  Fs.readdirSync(dir).filter(name => /\.pdf$/i.test(name) && !known.has(name)).sort().forEach(name => {
    const filePath = Path.join(dir, name)
    if (!Fs.statSync(filePath).isFile()) return
    ledger.files[name] = {
      sha256: sha256File(filePath), url: null, meetingURL: null, meetingName: null,
      downloadedAt: Fs.statSync(filePath).mtime.toISOString(), aliases: []
    }
    changed = true
  })
  return changed
}

/**
 * @param {String} dir a folder of PDFs
 * @returns {String|null} its archive folder ('<root>/pdfs.done/<season>' for '<root>/pdfs/<season>'), else null
 */
function archivedDir(dir) {
  const parent = Path.dirname(dir)
  if (Path.basename(parent) !== 'pdfs') return null
  return Path.join(Path.dirname(parent), 'pdfs.done', Path.basename(dir))
}

/**
 * Brings the 'archived' map in line with the PDFs of the archive folder (hashing only the new or changed ones; an entry
 * whose file is gone is dropped). Leaves a ledger without the map alone when there is no archive folder.
 * @returns {boolean} true when the ledger changed
 */
function syncArchived(dir, ledger) {
  const done = archivedDir(dir)
  const exists = done && Fs.existsSync(done) && Fs.statSync(done).isDirectory()
  if (!exists && ledger.archived === undefined) return false

  const before = JSON.stringify(ledger.archived || {})
  const known = ledger.archived || {}
  const archived = {}
  if (exists) {
    Fs.readdirSync(done).filter(name => /\.pdf$/i.test(name)).sort().forEach(name => {
      const filePath = Path.join(done, name)
      const stat = Fs.statSync(filePath)
      if (!stat.isFile()) return
      const entry = known[name]
      archived[name] = entry && entry.size === stat.size && entry.mtimeMs === stat.mtimeMs
        ? entry
        : { sha256: sha256File(filePath), size: stat.size, mtimeMs: stat.mtimeMs, aliases: (entry && entry.aliases) || [] }
    })
  }
  ledger.archived = archived
  return JSON.stringify(archived) !== before
}

/**
 * @returns {String|null} the name of an archived PDF with the same hash
 */
function findArchivedCopy(ledger, hash) {
  return Object.keys(ledger.archived || {}).find(name => ledger.archived[name].sha256 === hash) || null
}

/**
 * @returns {String|null} the name of an entry (other than +name+) with the same hash whose file still exists
 */
function findExistingCopy(dir, ledger, name, hash) {
  return Object.keys(ledger.files).find(other =>
    other !== name && ledger.files[other].sha256 === hash && Fs.existsSync(Path.join(dir, other))) || null
}

function dropPart(partPath) {
  Fs.rmSync(partPath, { force: true })
}

/**
 * Downloads a result PDF into +dir+ as +fileName+ following the rules of the module notes.
 *
 * @param {Object} options
 * @param {String} options.dir the 'pdfs/<season>' folder (assumed to exist)
 * @param {String} options.fileName the target name ('<date>-<meeting>-res.pdf')
 * @param {String} options.url the PDF URL
 * @param {String} [options.meetingURL] the FIN meeting page
 * @param {String} [options.meetingName] the meeting name found on the calendar page
 * @param {Function} options.download async (url, partPath) => any: writes the PDF to partPath (throws on failure)
 * @param {Date} [options.now]
 * @returns {Promise<{action: String, file: String}>} action: 'new' | 'replaced' | 'unchanged' | 'aliased' | 'archived'
 *          (file: the name holding the content; for 'archived', its name in 'pdfs.done/<season>')
 */
async function saveResultPdf({ dir, fileName, url, meetingURL = null, meetingName = null, download, now = new Date() }) {
  const targetPath = Path.join(dir, fileName)
  const partPath = `${targetPath}.part`
  const { ledger } = readLedger(dir)
  syncFolder(dir, ledger)
  syncArchived(dir, ledger)

  try {
    await download(url, partPath)
  } catch (err) {
    dropPart(partPath)
    throw err
  }
  const hash = sha256File(partPath)
  const stamp = now.toISOString()
  const entry = ledger.files[fileName]
  let result

  if (entry && Fs.existsSync(targetPath) && entry.sha256 === hash) {
    dropPart(partPath)
    if (!entry.url) entry.url = url
    if (!entry.meetingURL) entry.meetingURL = meetingURL
    if (!entry.meetingName) entry.meetingName = meetingName
    result = { action: 'unchanged', file: fileName }
  } else if (entry && Fs.existsSync(targetPath)) {
    Fs.renameSync(partPath, targetPath)
    Object.assign(entry, { sha256: hash, url, meetingURL, meetingName, downloadedAt: stamp })
    entry.aliases = entry.aliases || []
    result = { action: 'replaced', file: fileName }
  } else if (findExistingCopy(dir, ledger, fileName, hash)) {
    const keeper = findExistingCopy(dir, ledger, fileName, hash)
    dropPart(partPath)
    const keeperEntry = ledger.files[keeper]
    keeperEntry.aliases = keeperEntry.aliases || []
    if (!keeperEntry.aliases.includes(fileName)) keeperEntry.aliases.push(fileName)
    console.log(`   Result PDF '${fileName}' is identical to '${keeper}': no second copy, recorded as an alias`)
    result = { action: 'aliased', file: keeper }
  } else if (findArchivedCopy(ledger, hash)) {
    const archivedName = findArchivedCopy(ledger, hash)
    dropPart(partPath)
    const archivedEntry = ledger.archived[archivedName]
    archivedEntry.aliases = archivedEntry.aliases || []
    if (archivedName !== fileName && !archivedEntry.aliases.includes(fileName)) archivedEntry.aliases.push(fileName)
    console.log(`   Result PDF '${fileName}' is identical to the archived '${archivedName}': not downloaded again`)
    result = { action: 'archived', file: archivedName }
  } else {
    Fs.renameSync(partPath, targetPath)
    // The name may have been an alias of another entry until now: it is a real file from here on.
    Object.values(ledger.files).forEach(other => { other.aliases = (other.aliases || []).filter(alias => alias !== fileName) })
    ledger.files[fileName] = { sha256: hash, url, meetingURL, meetingName, downloadedAt: stamp, aliases: [] }
    result = { action: 'new', file: fileName }
  }
  writeLedger(dir, ledger)
  return result
}
//-----------------------------------------------------------------------------

module.exports = {
  LEDGER_FILENAME, LEDGER_VERSION,
  sha256File, readLedger, writeLedger, syncFolder, archivedDir, syncArchived, saveResultPdf
}
