'use strict';

const { readFile } = require('node:fs/promises');
const { existsSync } = require('node:fs');
const { createServer } = require('node:http');
const { join } = require('node:path');

const projectRoot = join(__dirname, '..');
const routerOrigin = 'http://127.0.0.1:8080';
const environmentNames = ['blue', 'green'];
const eventFiles = {
  release: 'release-events.jsonl',
  rollback: 'rollback-events.jsonl',
  drift: 'drift-events.jsonl',
};
const assets = new Map([
  ['/', ['index.html', 'text/html; charset=utf-8']],
  ['/style.css', ['style.css', 'text/css; charset=utf-8']],
  ['/client.js', ['client.js', 'text/javascript; charset=utf-8']],
]);

async function readJson(path) {
  return JSON.parse((await readFile(path, 'utf8')).replace(/^\uFEFF/, ''));
}

async function probeHealth(origin, expectedEnvironment, expectedVersion, expectedTarget) {
  try {
    const result = await fetch(new URL('/health', origin), {
      redirect: 'manual',
      signal: AbortSignal.timeout(8000),
    });
    const health = await result.json().catch(() => null);
    const version = typeof health?.version === 'string' ? health.version : null;
    const probe = { state: 'unhealthy', version, httpStatus: result.status };

    if (result.status !== 200) {
      return { ...probe, detail: `Health endpoint returned HTTP ${result.status}.` };
    }
    if (expectedTarget && result.headers.get('X-Horizon-Target') !== expectedTarget) {
      return { ...probe, detail: 'The router did not confirm the recovery destination.' };
    }
    if (health?.status !== 'ok' || health.environment !== expectedEnvironment || !version) {
      return { ...probe, detail: 'The health response did not identify the expected app.' };
    }
    if (expectedVersion && version !== expectedVersion) {
      return { ...probe, detail: `The route expects ${expectedVersion}, but the app reports ${version}.` };
    }
    return { ...probe, state: 'healthy', detail: 'Health endpoint returned HTTP 200.' };
  } catch {
    return { state: 'unreachable', version: null, httpStatus: null, detail: 'The health endpoint could not be reached.' };
  }
}

async function getStatus() {
  const [route, upstreams] = await Promise.all([
    readJson(join(projectRoot, 'router/route.json')).catch(() => {
      throw new Error('Check that router/route.json contains a valid route.');
    }),
    readJson(join(projectRoot, 'router/upstreams.json')).catch(() => {
      throw new Error('Configure the Azure URLs in router/upstreams.json.');
    }),
  ]);
  if (!environmentNames.includes(route?.activeEnvironment)) {
    throw new Error('Set the active environment to blue or green in router/route.json.');
  }
  if (!environmentNames.every(environment => typeof upstreams?.[environment] === 'string')) {
    throw new Error('Configure both Blue and Green URLs in router/upstreams.json.');
  }

  const active = {
    environment: route.activeEnvironment,
    version: typeof route.activeVersion === 'string' ? route.activeVersion : null,
    region: upstreams.regions?.[route.activeEnvironment] ?? upstreams.locations?.[route.activeEnvironment] ?? null,
  };
  const hasFallback = environmentNames.includes(route.previousEnvironment) &&
    route.previousEnvironment !== active.environment && typeof route.previousVersion === 'string' && route.previousVersion;
  const fallback = hasFallback ? { environment: route.previousEnvironment, version: route.previousVersion } : null;
  const recoveryActive = route.recoveryActive === true;
  const recovery = upstreams.recovery;
  if (recoveryActive && !recovery) throw new Error('The recovery route is selected without a configured endpoint.');
  const [router, blue, green, recoveryHealth] = await Promise.all([
    probeHealth(routerOrigin, recoveryActive ? recovery.environment : active.environment,
      recoveryActive ? recovery.version : active.version, recoveryActive ? 'recovery' : undefined),
    probeHealth(upstreams.blue, 'blue'),
    probeHealth(upstreams.green, 'green'),
    recovery?.url ? probeHealth(recovery.url, recovery.environment, recovery.version) : null,
  ]);

  return {
    checkedAt: new Date().toISOString(),
    active,
    fallback,
    router,
    servingRecovery: recoveryActive ? { region: recovery.region, environment: recovery.environment, version: recovery.version } : null,
    recovery: recoveryHealth ? {
      ...recoveryHealth,
      region: recovery.region,
      environment: recovery.environment,
      matchesProduction: recovery.environment === active.environment && recovery.version === active.version,
    } : null,
    simulatedOutage: existsSync(join(projectRoot, '.runtime/simulate-primary-outage')),
    environments: { blue, green },
  };
}

async function readEvents(source, filename) {
  let log;
  try {
    log = await readFile(join(projectRoot, '.runtime', filename), 'utf8');
  } catch (error) {
    if (error.code === 'ENOENT') return [];
    throw error;
  }

  const events = [];
  for (const line of log.trim().split(/\r?\n/).slice(-100)) {
    let record;
    try {
      record = JSON.parse(line);
    } catch {
      // A subsequent refresh can pick up a line which was still being written.
      continue;
    }
    if (typeof record?.type !== 'string' || typeof record.timestamp !== 'string' ||
        !Number.isFinite(Date.parse(record.timestamp))) continue;
    events.push({
      source,
      type: record.type,
      runId: typeof record.runId === 'string' ? record.runId : null,
      step: typeof record.step === 'string' ? record.step : null,
      timestamp: record.timestamp,
      environment: record.environment ?? record.activeEnvironment ?? null,
      version: record.version ?? record.activeVersion ?? record.approvedReleaseTag ?? null,
      previousEnvironment: record.previousEnvironment ?? null,
      previousVersion: record.previousVersion ?? null,
      fallbackEnvironment: record.fallbackEnvironment ?? null,
      fallbackVersion: record.fallbackVersion ?? null,
      observedReleaseTag: record.observedReleaseTag ?? null,
      restoredReleaseTag: record.restoredReleaseTag ?? null,
      recoverySeconds: Number.isFinite(record.recoverySeconds) ? record.recoverySeconds : null,
      recoveryRegion: record.recoveryRegion ?? null,
      simulation: record.simulation === true,
      message: typeof record.message === 'string' ? record.message : '',
    });
  }
  return events;
}

async function getActivity() {
  const logs = await Promise.all(Object.entries(eventFiles).map(([source, name]) => readEvents(source, name)));
  const events = logs.flat();
  const latestRelease = events.findLast(event => event.source === 'release') ?? null;
  return {
    latestRelease,
    events: events.reverse().sort((left, right) => Date.parse(right.timestamp) - Date.parse(left.timestamp)).slice(0, 50),
  };
}

const dashboard = createServer(async (request, response) => {
  response.setHeader('Cache-Control', 'no-store');
  if (request.method !== 'GET' && request.method !== 'HEAD') {
    response.writeHead(405, { Allow: 'GET, HEAD' });
    response.end();
    return;
  }

  const path = request.url.split('?')[0];
  if (path === '/api/status' || path === '/api/events') {
    try {
      const data = path === '/api/status' ? await getStatus() : await getActivity();
      response.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
      response.end(JSON.stringify(data));
    } catch (error) {
      response.writeHead(503, { 'Content-Type': 'application/json; charset=utf-8' });
      response.end(JSON.stringify({
        error: path === '/api/status' ? error.message : 'The activity logs could not be read.',
      }));
    }
    return;
  }

  const asset = assets.get(path);
  if (!asset) {
    response.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
    response.end('Page not found.');
    return;
  }

  try {
    const [filename, contentType] = asset;
    const content = await readFile(join(__dirname, filename));
    response.writeHead(200, { 'Content-Type': contentType });
    response.end(content);
  } catch {
    response.writeHead(500, { 'Content-Type': 'text/plain; charset=utf-8' });
    response.end('The dashboard file could not be read.');
  }
});

dashboard.listen(8081, '127.0.0.1', () => {
  console.log('Horizon AI dashboard listening on http://localhost:8081.');
});
