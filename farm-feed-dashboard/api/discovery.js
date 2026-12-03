// POST /api/discovery - a farm PC sends its one-time "where is the import data" scan (farm key).
// GET  /api/discovery - list the scans (dashboard password); ?id=<pathname> returns one scan.
import { json, secretMatches, dashboardAuthorized, farmIdFor } from '../lib/http.js';
import { putJson, getJson, listPaths } from '../lib/store.js';

const MAX_BYTES = 4 * 1024 * 1024;

export async function POST(request) {
  if (!secretMatches(request.headers.get('x-farm-key'), process.env.FARM_KEY)) return json({ ok: false, error: 'wrong farm key' }, 401);
  const text = await request.text();
  if (text.length > MAX_BYTES) return json({ ok: false, error: 'scan too large' }, 413);
  let scan;
  try { scan = JSON.parse(text.replace(/^\uFEFF/, '')); } catch { return json({ ok: false, error: 'not JSON' }, 400); }
  const farmId = farmIdFor(scan?.farmName || scan?.computer || 'unknown') || 'unknown';
  const pathname = `discovery/${farmId}/${new Date().toISOString().replace(/[:.]/g, '-')}.json`;
  await putJson(pathname, { receivedAt: new Date().toISOString(), ...scan });
  return json({ ok: true, id: pathname });
}

export async function GET(request) {
  if (!dashboardAuthorized(request)) return json({ error: 'wrong password' }, 401);
  const id = new URL(request.url).searchParams.get('id');
  if (id) {
    if (!/^discovery\/[a-z0-9-]+\/[A-Za-z0-9-]+\.json$/.test(id)) return json({ error: 'bad id' }, 400);
    const scan = await getJson(id);
    return scan ? json(scan) : json({ error: 'not found' }, 404);
  }
  return json({ scans: (await listPaths('discovery/')).sort().reverse() });
}
