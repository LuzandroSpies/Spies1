// POST /api/report - a farm PC sends its latest check result. Header x-farm-key must match FARM_KEY.
import { json, secretMatches, farmIdFor } from '../lib/http.js';
import { putJson } from '../lib/store.js';

const MAX_BYTES = 256 * 1024;
const STATUSES = new Set(['OK', 'WARN', 'FAIL', 'SKIP']);

export async function POST(request) {
  if (!process.env.FARM_KEY) return json({ ok: false, error: 'FARM_KEY is not set on the server' }, 500);
  if (!secretMatches(request.headers.get('x-farm-key'), process.env.FARM_KEY)) {
    return json({ ok: false, error: 'wrong farm key' }, 401);
  }
  const text = await request.text();
  if (text.length > MAX_BYTES) return json({ ok: false, error: 'report too large' }, 413);
  let report;
  try { report = JSON.parse(text.replace(/^\uFEFF/, '')); } catch { return json({ ok: false, error: 'not JSON' }, 400); }

  const farmName = typeof report?.farmName === 'string' ? report.farmName.trim().slice(0, 100) : '';
  const farmId = farmIdFor(farmName);
  if (!farmId) return json({ ok: false, error: 'farmName missing' }, 400);
  if (!STATUSES.has(report.overall)) return json({ ok: false, error: 'overall must be OK, WARN or FAIL' }, 400);

  const checks = (Array.isArray(report.checks) ? report.checks : report.checks ? [report.checks] : [])
    .slice(0, 200)
    .map((c) => ({
      name: String(c?.name ?? '').slice(0, 200),
      status: STATUSES.has(c?.status) ? c.status : 'WARN',
      message: String(c?.message ?? '').slice(0, 2000),
    }));
  const receivedAt = new Date().toISOString();
  const record = {
    farmId, farmName,
    system: String(report.system ?? '').slice(0, 40),
    computer: String(report.computer ?? '').slice(0, 100),
    checkedAt: String(report.checkedAt ?? '').slice(0, 40),
    overall: report.overall,
    manualChecks: String(report.manualChecks ?? '').slice(0, 2000),
    agentVersion: String(report.agentVersion ?? '').slice(0, 20),
    receivedAt, checks,
  };
  await putJson(`farms/${farmId}/latest.json`, record);
  await putJson(`farms/${farmId}/history/${receivedAt.slice(0, 10)}.json`, record);
  return json({ ok: true, farmId });
}
