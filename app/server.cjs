'use strict';
// runs on both azure web apps
const { readFileSync } = require('node:fs');
const { createServer } = require('node:http');
const { join } = require('node:path');

const { version } = require('./release.json');
const environment = process.env.APP_ENV?.trim().toLowerCase() || 'local';
const environmentNames = new Map([
  ['blue', 'Blue'],
  ['green', 'Green'],
  ['local', 'Local'],
]);
const environmentName = environmentNames.get(environment);
const simulateFailure = process.env.HORIZON_FAIL_HEALTH === 'true';
const failure = !environmentName ? 'invalid_environment' : simulateFailure ? 'simulated_failure' : undefined;
const healthResponse = JSON.stringify({
  status: failure ? 'unhealthy' : 'ok',
  environment: environmentName ? environment : 'unknown',
  version,
  reason: failure,
});

const page = readFileSync(join(__dirname, 'index.html'), 'utf8')
  .replace(/<!-- environment -->[^<]*<!-- \/environment -->/, environmentName ?? 'Unknown')
  .replace(/<!-- version -->[^<]*<!-- \/version -->/, version);

const server = createServer((request, response) => {
  response.setHeader('Cache-Control', 'no-store');

  if (request.method !== 'GET' && request.method !== 'HEAD') {
    response.writeHead(405, { Allow: 'GET, HEAD' });
    response.end();
    return;
  }

  const path = request.url.split('?')[0];

  if (path === '/health') {
    response.writeHead(failure ? 503 : 200, { 'Content-Type': 'application/json; charset=utf-8' });
    response.end(healthResponse);
    return;
  }

  if (path === '/') {
    response.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
    response.end(page);
    return;
  }

  response.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
  response.end('Page not found.');
});

const port = Number(process.env.PORT || 3000);
server.listen(port, '0.0.0.0', () => {
  console.log(`Horizon AI listening on port ${server.address().port}`);
});
