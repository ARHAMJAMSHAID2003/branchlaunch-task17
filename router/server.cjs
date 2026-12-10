'use strict';
// runs on computer and forwards request to the selected azure web app based on the selection in route.json
const { readFile } = require('node:fs/promises');
const { createServer } = require('node:http');
const { join } = require('node:path');
const { Readable } = require('node:stream');
const { pipeline } = require('node:stream/promises');

const upstreams = require('./upstreams.json');

const routeFile = join(__dirname, 'route.json');
const hostname = '127.0.0.1';
const port = 8080;

async function readActiveEnvironment() {
  const config = JSON.parse((await readFile(routeFile, 'utf8')).replace(/^\uFEFF/, ''));
  const target = config?.activeEnvironment;
  return typeof target === 'string' && Object.hasOwn(upstreams, target) ? target : null;
}

const router = createServer(async (request, response) => {
  response.setHeader('Cache-Control', 'no-store');

  if (request.method !== 'GET' && request.method !== 'HEAD') {
    response.writeHead(405, { Allow: 'GET, HEAD' });
    response.end();
    return;
  }

  if (!request.url?.startsWith('/')) {
    response.writeHead(400, { 'Content-Type': 'text/plain; charset=utf-8' });
    response.end('Invalid request path.');
    return;
  }

  const activeEnvironment = await readActiveEnvironment().catch(() => null);
  if (activeEnvironment === null) {
    response.writeHead(503, { 'Content-Type': 'text/plain; charset=utf-8' });
    response.end('Set activeEnvironment to blue or green in router/route.json.');
    return;
  }

  try {
    const upstream = await fetch(upstreams[activeEnvironment] + request.url, {
      method: request.method,
      redirect: 'manual',
      signal: AbortSignal.timeout(15000),
    });

    response.writeHead(upstream.status, {
      'Content-Type': upstream.headers.get('content-type') ?? 'application/octet-stream',
    });

    if (upstream.body) {
      await pipeline(Readable.fromWeb(upstream.body), response);
    } else {
      response.end();
    }
  } catch {
    if (response.headersSent) {
      response.destroy();
    } else {
      response.writeHead(502, { 'Content-Type': 'text/plain; charset=utf-8' });
      response.end(`Could not reach the ${activeEnvironment} environment.`);
    }
  }
});

router.listen(port, hostname, () => {
  console.log(`Horizon AI router listening on http://localhost:${port} with routing set by router/route.json.`);
});
