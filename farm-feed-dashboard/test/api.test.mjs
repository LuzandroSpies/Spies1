import { test, before } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';

process.env.LOCAL_STORE_DIR = mkdtempSync(path.join(os.tmpdir(), 'ffc-'));
process.env.FARM_KEY = 'farm-secret';
process.env.DASHBOARD_PASSWORD = 'dash-secret';
delete process.env.BLOB_READ_WRITE_TOKEN;

const report = (await import('../api/report.js')).POST;
const farms = (await import('../api/farms.js')).GET;
const farmKey = (await import('../api/farm-key.js')).GET;

const post = (body, key = 'farm-secret') => report(new Request('http://x/api/report', {
  method: 'POST', headers: { 'x-farm-key': key, 'content-type': 'application/json' },
  body: typeof body === 'string' ? body : JSON.stringify(body),
}));
const getFarms = (pw = 'dash-secret') => farms(new Request('http://x/api/farms', { headers: { authorization: 'Bearer ' + pw } }));

const sample = {
  farmName: 'Smith Dairy', system: 'DelPro', computer: 'FARMPC', checkedAt: '2026-12-03T09:00:00',
  overall: 'FAIL', manualChecks: 'Check ISO Error Monitoring',
  checks: [
    { name: 'Output folder empty', status: 'FAIL', message: '2 file(s) waiting -> Run the FinFarm DelPro server.' },
    { name: 'Program: Box', status: 'OK', message: 'Box is running.' },
  ],
};

test('rejects a wrong farm key', async () => {
  const r = await post(sample, 'nope');
  assert.equal(r.status, 401);
});

test('rejects bad reports', async () => {
  assert.equal((await post('not json')).status, 400);
  assert.equal((await post({ ...sample, farmName: '' })).status, 400);
  assert.equal((await post({ ...sample, overall: 'MAYBE' })).status, 400);
  assert.equal((await post('x'.repeat(300 * 1024))).status, 413);
});

test('stores a report and lists it for the dashboard', async () => {
  const r = await post(sample);
  assert.equal(r.status, 200);
  assert.deepEqual(await r.json(), { ok: true, farmId: 'smith-dairy' });

  // A PowerShell 5.1 report with a BOM and a single check sent as an object.
  const r2 = await post('﻿' + JSON.stringify({ ...sample, farmName: 'Jones Farm', system: 'Afimilk', overall: 'OK', checks: { name: 'x', status: 'OK', message: 'fine' } }));
  assert.equal(r2.status, 200);

  const res = await getFarms();
  assert.equal(res.status, 200);
  const data = await res.json();
  assert.equal(data.farms.length, 2);
  const smith = data.farms.find((f) => f.farmId === 'smith-dairy');
  assert.equal(smith.overall, 'FAIL');
  assert.equal(smith.offline, false);
  assert.equal(smith.checks.length, 2);
  assert.equal(smith.manualChecks, 'Check ISO Error Monitoring');
  const jones = data.farms.find((f) => f.farmId === 'jones-farm');
  assert.equal(jones.checks.length, 1);
});

test('dashboard needs the password', async () => {
  assert.equal((await getFarms('wrong')).status, 401);
  assert.equal((await farmKey(new Request('http://x/api/farm-key'))).status, 401);
  const k = await farmKey(new Request('http://x/api/farm-key', { headers: { authorization: 'Bearer dash-secret' } }));
  assert.deepEqual(await k.json(), { farmKey: 'farm-secret' });
});

test('a farm that has not reported for a while shows as offline', async () => {
  const { putJson } = await import('../lib/store.js');
  await putJson('farms/old-farm/latest.json', { ...sample, farmId: 'old-farm', farmName: 'Old Farm', receivedAt: new Date(Date.now() - 5 * 36e5).toISOString(), checks: [] });
  const data = await (await getFarms()).json();
  assert.equal(data.farms.find((f) => f.farmId === 'old-farm').offline, true);
});

test('discovery scans are stored and readable with the dashboard password', async () => {
  const { POST, GET } = await import('../api/discovery.js');
  const bad = await POST(new Request('http://x/api/discovery', { method: 'POST', headers: { 'x-farm-key': 'nope' }, body: '{}' }));
  assert.equal(bad.status, 401);
  const ok = await POST(new Request('http://x/api/discovery', { method: 'POST', headers: { 'x-farm-key': 'farm-secret' }, body: JSON.stringify({ farmName: 'Smith Dairy', sql: [{ database: 'AfiFarm' }] }) }));
  const { id } = await ok.json();
  assert.match(id, /^discovery\/smith-dairy\//);
  const auth = { authorization: 'Bearer dash-secret' };
  assert.equal((await GET(new Request('http://x/api/discovery'))).status, 401);
  const list = await (await GET(new Request('http://x/api/discovery', { headers: auth }))).json();
  assert.deepEqual(list.scans, [id]);
  const one = await (await GET(new Request('http://x/api/discovery?id=' + encodeURIComponent(id), { headers: auth }))).json();
  assert.equal(one.sql[0].database, 'AfiFarm');
});
