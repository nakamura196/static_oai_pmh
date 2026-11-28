// Runs the same requests against functions/oai.js (Cloudflare Pages Function) with the
// fixture directory standing in for the static assets, to show it agrees with Apache.
// usage: node test/apache/oai_js_check.mjs SITE_DIR uniform|column
import { readFileSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { onRequest } from '../../functions/oai.js';

const [site, mode] = process.argv.slice(2);
const here = dirname(fileURLToPath(import.meta.url));
const env = {
  ASSETS: {
    async fetch(url) {
      const file = join(site, new URL(url).pathname);
      return existsSync(file) ? new Response(readFileSync(file)) : new Response('', { status: 404 });
    },
  },
};
let fails = 0, total = 0;
for (const line of readFileSync(join(here, 'requests.tsv'), 'utf8').split('\n')) {
  if (!line || line.startsWith('#')) continue;
  const [m, query, expected] = line.split('\t');
  if (m !== mode && m !== 'both') continue;
  total++;
  const res = await onRequest({ request: new Request(`http://localhost/oai${query ? `?${query}` : ''}`), env });
  const body = await res.text();
  const got = (body.match(/<error code="([A-Za-z]+)"/) || body.match(/<\/request>\s*<([A-Za-z]+)/) || [])[1] || `HTTP ${res.status}`;
  if (got !== expected) fails++;
  console.log(`${got === expected ? 'ok  ' : 'FAIL'} ${got.padEnd(9)} ${expected.padEnd(24)} ${query || '(empty)'}`);
}
console.log(`${total - fails}/${total} passed (oai.js, ${mode})`);
process.exit(fails ? 1 : 0);
