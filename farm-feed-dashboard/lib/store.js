// Where farm reports are kept: private Vercel Blob storage on Vercel, a local folder otherwise (dev/tests).
import { promises as fs } from 'node:fs';
import path from 'node:path';

const useBlob = () => Boolean(process.env.BLOB_READ_WRITE_TOKEN || process.env.BLOB_STORE_ID);
const localDir = () => process.env.LOCAL_STORE_DIR || path.join(process.cwd(), '.local-store');

export async function putJson(pathname, data) {
  const body = JSON.stringify(data);
  if (useBlob()) {
    const { put } = await import('@vercel/blob');
    await put(pathname, body, {
      access: 'private', addRandomSuffix: false, allowOverwrite: true,
      contentType: 'application/json', cacheControlMaxAge: 60,
    });
    return;
  }
  const file = path.join(localDir(), pathname);
  await fs.mkdir(path.dirname(file), { recursive: true });
  await fs.writeFile(file, body);
}

export async function getJson(pathname) {
  if (useBlob()) {
    const { get } = await import('@vercel/blob');
    const res = await get(pathname, { access: 'private', useCache: false });
    if (!res || !res.stream) return null;
    return JSON.parse(await new Response(res.stream).text());
  }
  try { return JSON.parse(await fs.readFile(path.join(localDir(), pathname), 'utf8')); }
  catch (e) { if (e.code === 'ENOENT') return null; throw e; }
}

// Pathnames under a prefix.
export async function listPaths(prefix) {
  if (useBlob()) {
    const { list } = await import('@vercel/blob');
    const out = [];
    let cursor;
    do {
      const page = await list({ prefix, cursor, limit: 1000 });
      out.push(...page.blobs.map((b) => b.pathname));
      cursor = page.hasMore ? page.cursor : undefined;
    } while (cursor);
    return out;
  }
  const root = localDir();
  const out = [];
  async function walk(dir) {
    let entries;
    try { entries = await fs.readdir(dir, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      const full = path.join(dir, e.name);
      if (e.isDirectory()) await walk(full);
      else out.push(path.relative(root, full).split(path.sep).join('/'));
    }
  }
  await walk(root);
  return out.filter((p) => p.startsWith(prefix));
}
