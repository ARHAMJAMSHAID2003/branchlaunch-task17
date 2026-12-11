'use strict';

const environmentNames = new Map([['blue', 'Blue'], ['green', 'Green']]);
const healthLabels = new Map([
  ['healthy', 'Healthy'],
  ['unhealthy', 'Unhealthy'],
  ['unreachable', 'Unreachable'],
  ['not_configured', 'Not configured'],
]);
const releaseSteps = new Map([
  ['infrastructure', 'Deploying infrastructure'],
  ['upload', 'Uploading the app'],
  ['health', 'Checking staging'],
  ['promotion', 'Verifying promotion'],
  ['recovery', 'Updating cross-region recovery'],
]);
const eventLabels = new Map([
  ['release_progress', ['Release progress', 'info']],
  ['staging_passed', ['Staging passed', 'success']],
  ['staging_failed', ['Staging failed', 'failure']],
  ['promotion_succeeded', ['Traffic switched', 'success']],
  ['promotion_failed', ['Promotion failed', 'failure']],
  ['recovery_sync_succeeded', ['Cross-region copy verified', 'success']],
  ['recovery_sync_failed', ['Cross-region sync failed', 'failure']],
  ['rollback_recovered', ['Rollback verified', 'success']],
  ['rollback_blocked', ['Rollback blocked', 'failure']],
  ['rollback_unverified', ['Rollback unverified', 'failure']],
  ['regional_recovery', ['Regional recovery verified', 'success']],
  ['regional_recovery_unverified', ['Regional recovery unverified', 'failure']],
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
  const recovery = status.servingRecovery;
  element('live-route').dataset.environment = recovery ? 'recovery' : status.active.environment;
  const liveVersion = status.router.state === 'healthy' ? status.router.version : status.active.version;
  element('active-release').textContent = recovery
    ? `${releaseLabel(recovery.environment ?? status.active.environment, recovery.version)} (cross-region)`
    : releaseLabel(status.active.environment, liveVersion);
  element('fallback-release').textContent = status.fallback
    ? releaseLabel(status.fallback.environment, status.fallback.version)
    : 'None recorded';
  showHealth('router-state', status.router);
  const location = recovery?.region ?? status.active.region;
  element('router-detail').textContent = location ? `${regionName(location)}. ${status.router.detail}` : status.router.detail;
  showNotice('outage-drill', status.simulatedOutage
    ? 'Simulated primary-region outage. The Azure app cards show direct health checks.' : '');
  element('last-checked').textContent = `Last checked ${timeFormat.format(new Date(status.checkedAt))}`;

  for (const [environment, probe] of Object.entries(status.environments)) {
    element(`${environment}-version`).textContent = probe.version ?? '—';
    showHealth(`${environment}-state`, probe);
    element(`${environment}-detail`).textContent = probe.detail;
  }
  const standbyRecovery = status.recovery ?? {
    state: 'not_configured', version: null, detail: 'No recovery endpoint is registered.',
  };
  element('recovery-version').textContent = releaseLabel(standbyRecovery.environment, standbyRecovery.version) || standbyRecovery.version || '—';
  showHealth('recovery-state', standbyRecovery);
  const readiness = standbyRecovery.matchesProduction === false ? ' The registered copy does not match production.' : '';
  element('recovery-detail').textContent = standbyRecovery.region
    ? `${regionName(standbyRecovery.region)}. ${standbyRecovery.detail}${readiness}`
    : standbyRecovery.detail;
}

function regionName(region) {
  return ({
    indiasouthcentral: 'India South Central', malaysiawest: 'Malaysia West',
    eastasia: 'East Asia', koreacentral: 'Korea Central', austriaeast: 'Austria East',
    uaenorth: 'UAE North', polandcentral: 'Poland Central', swedencentral: 'Sweden Central',
  })[region] ?? region;
}

function renderLatestRelease(event) {
  const result = element('run-result');
  const target = element('run-target');
  const detail = element('run-detail');
  target.textContent = event ? releaseLabel(event.environment, event.version) : '';
  result.textContent = event
    ? (event.type === 'release_progress' ? releaseSteps.get(event.step) ?? 'Release progress' : eventLabels.get(event.type)?.[0] ?? 'Release update')
    : 'No release activity logged yet.';
  detail.textContent = event?.message ?? '';
  result.dataset.outcome = eventLabels.get(event?.type)?.[1] ?? 'info';

  const stages = [...releaseSteps.keys()];
  const position = stages.indexOf(event?.step);
  element('recovery-step').hidden = event?.step !== 'recovery';
  element('run-steps').hidden = !event?.runId || position === -1;
  if (position === -1 || !event?.runId) return;
  const failed = event.type.endsWith('_failed');
  const passed = event.type === 'staging_passed' || event.type === 'promotion_succeeded' || event.type === 'recovery_sync_succeeded';
  for (const [index, step] of stages.entries()) {
    const label = element(`step-${step}`);
    label.textContent = index < position ? 'Passed'
      : index > position ? 'Pending'
        : failed ? 'Failed' : passed ? 'Passed' : 'Started';
    label.dataset.state = label.textContent.toLowerCase();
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
  if (event.recoveryRegion) {
    return `${regionName(event.recoveryRegion)} · ${event.version}${event.simulation ? ' · Drill' : ''}`;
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
    const activity = await getJson('/api/events');
    events = activity.events;
    renderLatestRelease(activity.latestRelease);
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
