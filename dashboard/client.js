'use strict';

const environmentNames = new Map([['blue', 'Blue'], ['green', 'Green']]);
const healthLabels = new Map([
  ['healthy', 'Healthy'],
  ['unhealthy', 'Unhealthy'],
  ['unreachable', 'Unreachable'],
]);
const eventLabels = new Map([
  ['staging_passed', ['Staging passed', 'success']],
  ['staging_failed', ['Staging failed', 'failure']],
  ['promotion_succeeded', ['Traffic switched', 'success']],
  ['promotion_failed', ['Promotion failed', 'failure']],
  ['rollback_recovered', ['Rollback verified', 'success']],
  ['rollback_blocked', ['Rollback blocked', 'failure']],
  ['rollback_unverified', ['Rollback unverified', 'failure']],
  ['router_unhealthy', ['Router unhealthy', 'failure']],
  ['drift_detected', ['Drift detected', 'info']],
  ['drift_repaired', ['Drift repaired', 'success']],
  ['drift_repair_failed', ['Drift repair failed', 'failure']],
]);
const dateFormat = new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeStyle: 'medium' });
const timeFormat = new Intl.DateTimeFormat(undefined, { timeStyle: 'medium' });
const secondsFormat = new Intl.NumberFormat(undefined, { maximumFractionDigits: 2 });
const element = id => document.getElementById(id);
const filterButtons = document.querySelectorAll('[data-source]');

let events = null;
let selectedSource = 'all';

function releaseLabel(environment, version) {
  const name = environmentNames.get(environment);
  return name && version ? `${name} · ${version}` : name ?? '';
}

function showNotice(id, message) {
  const notice = element(id);
  notice.textContent = message;
  notice.hidden = !message;
}

function showHealth(id, probe) {
  const status = element(id);
  status.dataset.state = probe.state;
  status.textContent = healthLabels.get(probe.state) ?? 'Unknown';
}

function renderStatus(status) {
  element('live-route').dataset.environment = status.active.environment;
  const liveVersion = status.router.state === 'healthy' ? status.router.version : status.active.version;
  element('active-release').textContent = releaseLabel(status.active.environment, liveVersion);
  element('fallback-release').textContent = status.fallback
    ? releaseLabel(status.fallback.environment, status.fallback.version)
    : 'None recorded';
  showHealth('router-state', status.router);
  element('router-detail').textContent = status.router.detail;
  element('last-checked').textContent = `Last checked ${timeFormat.format(new Date(status.checkedAt))}`;

  for (const [environment, probe] of Object.entries(status.environments)) {
    element(`${environment}-version`).textContent = probe.version ?? '—';
    showHealth(`${environment}-state`, probe);
    element(`${environment}-detail`).textContent = probe.detail;
  }
}

function eventContext(event) {
  const release = releaseLabel(event.environment, event.version);
  if (event.type === 'promotion_succeeded' && event.previousEnvironment) {
    return `${releaseLabel(event.previousEnvironment, event.previousVersion)} → ${release}`;
  }
  if (event.type === 'rollback_recovered' && event.fallbackEnvironment) {
    return `${release} → ${releaseLabel(event.fallbackEnvironment, event.fallbackVersion)}`;
  }
  return release;
}

function activityRow(event) {
  const row = document.createElement('li');
  row.className = 'event';
  const [label, outcome] = eventLabels.get(event.type) ?? [event.type.replaceAll('_', ' '), 'info'];
  row.dataset.outcome = outcome;

  const summary = document.createElement('div');
  const title = document.createElement('span');
  title.className = 'event-name';
  title.textContent = label;
  summary.append(title);

  const context = document.createElement('span');
  context.className = 'event-context';
  context.textContent = eventContext(event);
  if (context.textContent) summary.append(context);

  if (event.message) {
    const detail = document.createElement('p');
    detail.className = 'event-detail';
    detail.textContent = event.message;
    summary.append(detail);
  }

  const metadata = document.createElement('div');
  metadata.className = 'event-time';
  const timestamp = document.createElement('time');
  timestamp.dateTime = event.timestamp;
  timestamp.textContent = dateFormat.format(new Date(event.timestamp));
  metadata.append(timestamp);

  if (Number.isFinite(event.recoverySeconds)) {
    const duration = document.createElement('span');
    duration.className = 'recovery-time';
    duration.textContent = `Recovered in ${secondsFormat.format(event.recoverySeconds)} s`;
    metadata.append(duration);
  }

  row.append(summary, metadata);
  return row;
}

function renderActivity() {
  if (events === null) return;
  const visible = events.filter(event => selectedSource === 'all' || event.source === selectedSource);
  const empty = element('activity-empty');
  empty.hidden = visible.length > 0;
  empty.textContent = selectedSource === 'all' ? 'No activity logged yet.' : 'No events in this category yet.';
  element('activity-list').replaceChildren(...visible.map(activityRow));
}

for (const button of filterButtons) {
  button.addEventListener('click', () => {
    selectedSource = button.dataset.source;
    for (const filter of filterButtons) {
      filter.setAttribute('aria-pressed', String(filter === button));
    }
    renderActivity();
  });
}

async function getJson(path) {
  const response = await fetch(path, { cache: 'no-store' });
  const data = await response.json();
  if (!response.ok) throw new Error(data.error ?? 'The dashboard request failed.');
  return data;
}

async function refreshStatus() {
  try {
    renderStatus(await getJson('/api/status'));
    showNotice('status-error', '');
  } catch (error) {
    showNotice('status-error', `Current health checks unavailable. ${error.message}`);
  }
}

async function refreshActivity() {
  try {
    events = (await getJson('/api/events')).events;
    renderActivity();
    showNotice('activity-error', '');
  } catch (error) {
    if (events === null) element('activity-empty').hidden = true;
    showNotice('activity-error', `Current activity unavailable. ${error.message}`);
  }
}

async function refresh() {
  await Promise.all([refreshStatus(), refreshActivity()]);
  setTimeout(refresh, 10000);
}

refresh();
