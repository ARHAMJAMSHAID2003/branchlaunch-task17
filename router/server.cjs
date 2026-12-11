'use strict';
// runs on computer and forwards request to the selected azure web app based on the selection in route.json
const { readFile } = require('node:fs/promises');
const { existsSync } = require('node:fs');
const { createServer } = require('node:http');
const { join } = require('node:path');
const { Readable } = require('node:stream');
const { pipeline } = require('node:stream/promises');

const routeFile = join(__dirname, 'route.json');
const upstreamFile = join(__dirname, 'upstreams.json');
const drillFlag = join(__dirname, '../.runtime/simulate-primary-outage');
const hostname = '127.0.0.1';
const port = 8080;

async function readTarget() {
  const [route, upstreams] = await Promise.all([routeFile, upstreamFile].map(async file =>
    JSON.parse((await readFile(file, 'utf8')).replace(/^\uFEFF/, ''))
  ));
  const environment = route?.activeEnvironment;
  if (environment !== 'blue' && environment !== 'green') return null;
  if (route.recoveryActive === true) {
    const origin = upstreams?.recovery?.url;
    return typeof origin === 'string' && origin ? { environment: 'recovery', origin } : null;
  }
  const origin = upstreams?.[environment];
  return typeof origin === 'string' && origin ? { environment, origin } : null;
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

  const target = await readTarget().catch(() => null);
  if (target === null) {
    response.writeHead(503, { 'Content-Type': 'text/plain; charset=utf-8' });
    response.end('Check the active environment and its URL in the router configuration.');
    return;
  }
  response.setHeader('X-Horizon-Target', target.environment);
  if (target.environment !== 'recovery' && existsSync(drillFlag)) {
    response.writeHead(503, { 'Content-Type': 'text/plain; charset=utf-8' });
    response.end('Primary region unavailable in the local recovery drill.');
    return;
  }

  try {
    const upstream = await fetch(target.origin + request.url, {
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
      response.end(`Could not reach the ${target.environment} environment.`);
    }
  }
});

router.listen(port, hostname, () => {
  console.log(`Horizon AI router listening on http://localhost:${port} with routing set by router/route.json.`);
});
