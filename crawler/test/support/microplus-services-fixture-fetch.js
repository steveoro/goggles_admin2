const fs = require('fs');
const path = require('path');

// Files of the MasterSamorin2026 site cut down to a few rows (real structure, invented swimmers).
const fixture = JSON.parse(fs.readFileSync(
  path.resolve(__dirname, '../../data/samples/microplus_services/samorin-sample.json'),
  'utf8'
));

function response(status, bytes = Buffer.alloc(0)) {
  return {
    ok: status === 200,
    status,
    arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
  };
}

// Serves the fixture's files as bytes, each in its own encoding (UTF-8 with a BOM, or windows-1252 as the site does).
// `files` overrides the fixture's content by path: null = 404.
function fixtureFetch(files = {}) {
  const requested = [];
  const fetchImpl = async (url) => {
    const name = decodeURIComponent(url.slice(fixture.baseUrl.length + 1));
    requested.push(name);
    const content = name in files ? files[name] : fixture.files[name];
    if (!url.startsWith(`${fixture.baseUrl}/`) || !content) return response(404);
    const text = JSON.stringify(content);
    return response(200, fixture.windows1252.includes(name) ? Buffer.from(text, 'latin1') : Buffer.from(`\uFEFF${text}`, 'utf8'));
  };
  fetchImpl.requested = requested;
  return fetchImpl;
}

module.exports = { fixture, fixtureFetch };
