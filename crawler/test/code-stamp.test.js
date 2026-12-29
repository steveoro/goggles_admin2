const { expect } = require('chai');
const fs = require('fs');
const os = require('os');
const path = require('path');
const CodeStamp = require('../server/code-stamp');

// A running crawler server keeps the code it loaded at its start. On 24 Dec 2026 a server started before a new crawler
// existed answered that crawler's first request with the old one. The server now tells the stamp of the code it loaded
// and the stamp of the files on disk (GET /code_stamp), so the admin app can restart a server left behind.
describe('crawler code stamp', () => {
  let root;
  const write = (file, text) => {
    fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true });
    fs.writeFileSync(path.join(root, file), text);
  };

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), 'crawler-code-stamp-'));
    write('server/index.js', 'one');
    write('server/api.js', 'two');
    write('package.json', '{}');
  });
  afterEach(() => fs.rmSync(root, { recursive: true, force: true }));

  it('is a SHA-1, the same for the same files', () => {
    const stamp = CodeStamp.codeStamp(root);
    expect(stamp).to.match(/^[0-9a-f]{40}$/);
    fs.utimesSync(path.join(root, 'server/api.js'), new Date(), new Date()); // (a touch, e.g. a git checkout)
    expect(CodeStamp.codeStamp(root)).to.equal(stamp);
  });

  it('changes with the text of a server file', () => {
    const stamp = CodeStamp.codeStamp(root);
    write('server/api.js', 'two, changed');
    expect(CodeStamp.codeStamp(root)).not.to.equal(stamp);
  });

  it('changes with a new or a removed server file, in any folder depth', () => {
    const stamp = CodeStamp.codeStamp(root);
    write('server/parsers/new-crawler.js', 'three');
    const added = CodeStamp.codeStamp(root);
    expect(added).not.to.equal(stamp);
    fs.rmSync(path.join(root, 'server/parsers/new-crawler.js'));
    expect(CodeStamp.codeStamp(root)).to.equal(stamp);
    fs.rmSync(path.join(root, 'server/api.js'));
    expect(CodeStamp.codeStamp(root)).not.to.equal(stamp);
  });

  it('changes with the packages', () => {
    const stamp = CodeStamp.codeStamp(root);
    write('package.json', '{"dependencies":{}}');
    const changed = CodeStamp.codeStamp(root);
    expect(changed).not.to.equal(stamp);
    write('package-lock.json', '{}');
    expect(CodeStamp.codeStamp(root)).not.to.equal(changed);
  });

  it('tells a moved text from a renamed file', () => {
    write('server/a.js', 'x');
    write('server/b.js', '');
    const stamp = CodeStamp.codeStamp(root);
    write('server/a.js', '');
    write('server/b.js', 'x');
    expect(CodeStamp.codeStamp(root)).not.to.equal(stamp);
  });

  it('ignores what the server does not load', () => {
    const stamp = CodeStamp.codeStamp(root);
    write('data/results.new/262/meeting.json', '{}');
    write('test/some.test.js', 'test');
    write('crawler-status.json', '{}');
    write('server/notes.md', 'notes');
    write('server/.#api.js', 'an editor lock file');
    write('node_modules/express/index.js', 'express');
    fs.symlinkSync(path.join(root, 'missing.js'), path.join(root, 'server/dangling.js'));
    expect(CodeStamp.codeStamp(root)).to.equal(stamp);
  });

  describe('tracker', () => {
    it('reports the server as current until a file changes', () => {
      const tracker = CodeStamp.track(root);
      const before = tracker.report();
      expect(before).to.include({ stale: false, loaded: CodeStamp.codeStamp(root), current: CodeStamp.codeStamp(root) });
      expect(Date.parse(before.started_at)).to.be.closeTo(Date.now(), 5000);

      write('server/api.js', 'two, changed');
      const after = tracker.report();
      expect(after).to.include({ stale: true, loaded: before.loaded, started_at: before.started_at });
      expect(after.current).to.equal(CodeStamp.codeStamp(root)).and.not.to.equal(before.loaded);
    });

    it('is current again when the file is put back', () => {
      const tracker = CodeStamp.track(root);
      write('server/api.js', 'two, changed');
      write('server/api.js', 'two');
      expect(tracker.report().stale).to.equal(false);
    });
  });

  it('tracks the crawler folder for the server', () => {
    const report = CodeStamp.report();
    expect(report.loaded).to.equal(CodeStamp.codeStamp(path.join(__dirname, '..')));
    expect(report).to.include({ stale: false });
  });
});
