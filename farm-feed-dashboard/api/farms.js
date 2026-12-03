// GET /api/farms - latest result of every farm (dashboard password required as a Bearer token).
import { json, dashboardAuthorized } from '../lib/http.js';
import { listPaths, getJson } from '../lib/store.js';

export async function GET(request) {
  if (!process.env.DASHBOARD_PASSWORD) return json({ error: 'DASHBOARD_PASSWORD is not set on the server' }, 500);
  if (!dashboardAuthorized(request)) return json({ error: 'wrong password' }, 401);

  const staleHours = Number(process.env.STALE_HOURS || 3);
  const now = Date.now();
  const paths = (await listPaths('farms/')).filter((p) => /^farms\/[^/]+\/latest\.json$/.test(p));
  const farms = (await Promise.all(paths.map((p) => getJson(p)))).filter(Boolean).map((f) => {
    const ageHours = (now - Date.parse(f.receivedAt)) / 36e5;
    return { ...f, ageHours: Math.round(ageHours * 10) / 10, offline: ageHours > staleHours };
  });
  return json({ farms, staleHours, serverTime: new Date(now).toISOString() });
}
