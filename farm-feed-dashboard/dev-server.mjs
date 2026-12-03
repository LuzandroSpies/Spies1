// Local server for development and tests: serves the dashboard and runs api/*.js like Vercel does.
// FARM_KEY=k DASHBOARD_PASSWORD=p LOCAL_STORE_DIR=./.local-store PORT=3000 node dev-server.mjs
import http from 'node:http';
import { promises as fs } from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = path.dirname(fileURLToPath(import.meta.url));
const port = Number(process.env.PORT || 3000);
const types = { '.html': 'text/html; charset=utf-8', '.zip': 'application/zip', '.json': 'application/json' };

http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, `http://localhost:${port}`);
    if (url.pathname.startsWith('/api/')) {
      const name = url.pathname.slice(5).replace(/[^a-z0-9-]/gi, '');
      const mod = await import(pathToFileURL(path.join(root, 'api', name + '.js')).href).catch(() => null);
      const handler = mod?.[req.method];
      if (!handler) { res.writeHead(mod ? 405 : 404).end(); return; }
      const chunks = [];
      for await (const c of req) chunks.push(c);
      const request = new Request(url, {
        method: req.method, headers: req.headers,
        body: ['GET', 'HEAD'].includes(req.method) ? undefined : Buffer.concat(chunks),
      });
      const response = await handler(request);
      res.writeHead(response.status, Object.fromEntries(response.headers));
      res.end(Buffer.from(await response.arrayBuffer()));
      return;
    }
    const file = url.pathname === '/' ? 'index.html' : url.pathname.slice(1);
    if (file.includes('..') || !['index.html', 'FarmFeedCheck-Setup.zip'].includes(file)) { res.writeHead(404).end(); return; }
    const data = await fs.readFile(path.join(root, file));
    res.writeHead(200, { 'content-type': types[path.extname(file)] || 'application/octet-stream' }).end(data);
  } catch (e) {
    console.error(e);
    res.writeHead(500).end(String(e));
  }
}).listen(port, () => console.log(`listening on http://localhost:${port}`));
