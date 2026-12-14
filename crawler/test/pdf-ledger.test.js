const fs = require('fs');
const os = require('os');
const path = require('path');
const { expect } = require('chai');
const PdfLedger = require('../server/pdf-ledger');

// Never touches the real crawler/data: every example works in its own temp folder, the "download" writes a buffer.
describe('PdfLedger', () => {
  let dir;
  const downloader = content => async (_url, partPath) => fs.writeFileSync(partPath, content);
  const save = (fileName, content, extra = {}) => PdfLedger.saveResultPdf({
    dir, fileName, url: `https://x.test/${fileName}`, meetingURL: 'https://x.test/meeting/1', meetingName: 'Meeting', download: downloader(content), ...extra
  });
  const ledger = () => JSON.parse(fs.readFileSync(path.join(dir, 'downloads.json'), 'utf8'));
  const files = () => fs.readdirSync(dir).sort();

  beforeEach(() => { dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pdf-ledger-')); });
  afterEach(() => { fs.rmSync(dir, { recursive: true, force: true }); });

  it('saves a new PDF and writes the ledger entry', async () => {
    const result = await save('a-res.pdf', 'AAA');
    expect(result).to.deep.equal({ action: 'new', file: 'a-res.pdf' });
    expect(files()).to.deep.equal(['a-res.pdf', 'downloads.json']);
    const entry = ledger().files['a-res.pdf'];
    expect(ledger().version).to.equal(1);
    expect(entry.sha256).to.equal(PdfLedger.sha256File(path.join(dir, 'a-res.pdf')));
    expect(entry).to.include({ url: 'https://x.test/a-res.pdf', meetingURL: 'https://x.test/meeting/1', meetingName: 'Meeting' });
    expect(entry.aliases).to.deep.equal([]);
    expect(new Date(entry.downloadedAt).toISOString()).to.equal(entry.downloadedAt);
  });

  it('same name, same content: drops the part and leaves the entry (downloadedAt included) alone', async () => {
    await save('a-res.pdf', 'AAA', { now: new Date('2026-01-01T00:00:00Z') });
    const result = await save('a-res.pdf', 'AAA', { now: new Date('2026-02-02T00:00:00Z') });
    expect(result.action).to.equal('unchanged');
    expect(files()).to.deep.equal(['a-res.pdf', 'downloads.json']);
    expect(ledger().files['a-res.pdf'].downloadedAt).to.equal('2026-01-01T00:00:00.000Z');
  });

  it('same name, other content: replaces the file and updates the entry, keeping the aliases', async () => {
    await save('a-res.pdf', 'AAA');
    await save('a2-res.pdf', 'AAA');
    const result = await save('a-res.pdf', 'BBB');
    expect(result.action).to.equal('replaced');
    expect(fs.readFileSync(path.join(dir, 'a-res.pdf'), 'utf8')).to.equal('BBB');
    expect(ledger().files['a-res.pdf'].sha256).to.equal(PdfLedger.sha256File(path.join(dir, 'a-res.pdf')));
    expect(ledger().files['a-res.pdf'].aliases).to.deep.equal(['a2-res.pdf']);
  });

  it('other name, same content: no second copy, the name becomes an alias (once)', async () => {
    await save('a-res.pdf', 'AAA');
    expect((await save('a_2026-res.pdf', 'AAA')).action).to.equal('aliased');
    expect((await save('a_2026-res.pdf', 'AAA')).action).to.equal('aliased');
    expect(files()).to.deep.equal(['a-res.pdf', 'downloads.json']);
    expect(ledger().files['a-res.pdf'].aliases).to.deep.equal(['a_2026-res.pdf']);
  });

  it('builds the missing ledger from the PDFs already in the folder, which then take part in the comparison', async () => {
    fs.writeFileSync(path.join(dir, 'old-res.pdf'), 'OLD');
    fs.writeFileSync(path.join(dir, 'other-res.pdf'), 'OTHER');
    const result = await save('new-name-res.pdf', 'OLD');
    expect(result).to.deep.equal({ action: 'aliased', file: 'old-res.pdf' });
    expect(files()).to.deep.equal(['downloads.json', 'old-res.pdf', 'other-res.pdf']);
    expect(Object.keys(ledger().files)).to.deep.equal(['old-res.pdf', 'other-res.pdf']);
    expect(ledger().files['old-res.pdf'].aliases).to.deep.equal(['new-name-res.pdf']);
    expect(ledger().files['other-res.pdf'].meetingURL).to.equal(null);
  });

  it('adds a PDF missing from an existing ledger before comparing', async () => {
    await save('a-res.pdf', 'AAA');
    fs.writeFileSync(path.join(dir, 'b-res.pdf'), 'BBB');
    expect((await save('b2-res.pdf', 'BBB')).file).to.equal('b-res.pdf');
    expect(ledger().files['b-res.pdf'].aliases).to.deep.equal(['b2-res.pdf']);
  });

  it('ignores an entry whose file is gone: the content is saved as a new file', async () => {
    await save('a-res.pdf', 'AAA');
    fs.rmSync(path.join(dir, 'a-res.pdf'));
    const result = await save('b-res.pdf', 'AAA');
    expect(result.action).to.equal('new');
    expect(files()).to.deep.equal(['b-res.pdf', 'downloads.json']);
  });

  it('a name that was an alias and gets different content becomes a real file and leaves the aliases', async () => {
    await save('a-res.pdf', 'AAA');
    await save('b-res.pdf', 'AAA');
    expect(ledger().files['a-res.pdf'].aliases).to.deep.equal(['b-res.pdf']);
    await save('b-res.pdf', 'BBB');
    expect(ledger().files['a-res.pdf'].aliases).to.deep.equal([]);
    expect(ledger().files['b-res.pdf']).to.exist;
  });

  it('keeps a corrupt ledger as downloads.json.bad and starts a new one', async () => {
    fs.writeFileSync(path.join(dir, 'downloads.json'), '{ not json');
    await save('a-res.pdf', 'AAA');
    expect(fs.readFileSync(path.join(dir, 'downloads.json.bad'), 'utf8')).to.equal('{ not json');
    expect(Object.keys(ledger().files)).to.deep.equal(['a-res.pdf']);
  });

  it('removes the part and rethrows when the download fails, leaving the ledger and the file as they were', async () => {
    await save('a-res.pdf', 'AAA');
    const before = fs.readFileSync(path.join(dir, 'downloads.json'), 'utf8');
    const failing = async (_url, partPath) => { fs.writeFileSync(partPath, 'half'); throw new Error('boom'); };
    let error = null;
    try { await save('a-res.pdf', 'x', { download: failing }); } catch (err) { error = err; }
    expect(error.message).to.equal('boom');
    expect(files()).to.deep.equal(['a-res.pdf', 'downloads.json']);
    expect(fs.readFileSync(path.join(dir, 'downloads.json'), 'utf8')).to.equal(before);
    expect(fs.readFileSync(path.join(dir, 'a-res.pdf'), 'utf8')).to.equal('AAA');
  });

  it('leaves no temp file behind after a write', async () => {
    await save('a-res.pdf', 'AAA');
    expect(files().filter(name => name.includes('.tmp-') || name.endsWith('.part'))).to.deep.equal([]);
  });
  // 0.20.18: the PDFs archived to 'pdfs.done/<season>' (Archive button or clean-up of the admin) are known by content.
  describe('archived PDFs', () => {
    let root;
    let done;

    beforeEach(() => {
      root = fs.mkdtempSync(path.join(os.tmpdir(), 'pdf-ledger-root-'));
      dir = path.join(root, 'pdfs', '262');
      done = path.join(root, 'pdfs.done', '262');
      fs.mkdirSync(dir, { recursive: true });
      fs.mkdirSync(done, { recursive: true });
    });
    afterEach(() => { fs.rmSync(root, { recursive: true, force: true }); });

    it('finds the archived folder of a season folder of pdfs, and nothing elsewhere', () => {
      expect(PdfLedger.archivedDir(dir)).to.equal(done);
      expect(PdfLedger.archivedDir(path.join(root, 'other', '262'))).to.equal(null);
    });

    it('drops a download identical to an archived PDF (any name) and records the alias', async () => {
      fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
      expect(await save('a_renamed-res.pdf', 'AAA')).to.deep.equal({ action: 'archived', file: 'a-res.pdf' });
      expect(files()).to.deep.equal(['downloads.json']);
      expect(ledger().archived['a-res.pdf']).to.include({ sha256: PdfLedger.sha256File(path.join(done, 'a-res.pdf')), size: 3 });
      expect(ledger().archived['a-res.pdf'].aliases).to.deep.equal(['a_renamed-res.pdf']);
      expect(ledger().files).to.deep.equal({});
    });

    it('drops a download identical to the archived PDF of the same name, without an alias', async () => {
      fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
      expect(await save('a-res.pdf', 'AAA')).to.deep.equal({ action: 'archived', file: 'a-res.pdf' });
      expect(ledger().archived['a-res.pdf'].aliases).to.deep.equal([]);
    });

    it('downloads a republished PDF (other content under an archived name)', async () => {
      fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
      expect((await save('a-res.pdf', 'BBB')).action).to.equal('new');
      expect(files()).to.deep.equal(['a-res.pdf', 'downloads.json']);
    });

    it('prefers a copy still in the working folder to an archived one', async () => {
      fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
      fs.writeFileSync(path.join(dir, 'b-res.pdf'), 'AAA');
      expect(await save('c-res.pdf', 'AAA')).to.deep.equal({ action: 'aliased', file: 'b-res.pdf' });
    });

    it('hashes an archived PDF again when it changes, and forgets one moved back', async () => {
      fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAA');
      await save('x-res.pdf', 'XXX');
      fs.writeFileSync(path.join(done, 'a-res.pdf'), 'AAAA');
      expect((await save('y-res.pdf', 'AAAA')).action).to.equal('archived');
      fs.renameSync(path.join(done, 'a-res.pdf'), path.join(dir, 'a-res.pdf'));
      expect(await save('a2-res.pdf', 'AAAA')).to.deep.equal({ action: 'aliased', file: 'a-res.pdf' });
      expect(ledger().archived).to.deep.equal({});
    });

    it('works without the pdfs.done folder and with a ledger written before the archived map', async () => {
      fs.rmSync(done, { recursive: true, force: true });
      fs.writeFileSync(path.join(dir, 'downloads.json'), JSON.stringify({ version: 1, files: {} }));
      expect((await save('a-res.pdf', 'AAA')).action).to.equal('new');
      expect(ledger().archived).to.equal(undefined);
    });
  });
});
