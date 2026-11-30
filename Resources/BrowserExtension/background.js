// Sweep Browser Care: the pop-up's worker. Keeps each tab's open time, measures what tabs cost, pauses
// and resumes tabs, and sends Sweep a list of the open tabs and carries out Sweep's requests.
// Talks only to Sweep's native messaging host (local.sweep.browser) on this Mac.
'use strict';
importScripts('lib.js');

const HOST = 'local.sweep.browser';
const PROTOCOL = 1;
const BASE = chrome.runtime.getURL('');
let port = null;
let opened = null;      // tab id -> first time this extension saw the tab open (ms)
let pending = null;     // debounce timer for snapshots

// --- open times ------------------------------------------------------------------------------
async function openedTimes() {
  if (opened) return opened;
  const s = await chrome.storage.local.get('opened');
  opened = s.opened || {};
  return opened;
}

// A tab as the pop-up and Sweep see it: a paused tab shows its own page's address, title and icon.
function view(t, times) {
  const s = BC.suspendedInfo(t.url || '', BASE);
  return {
    id: t.id, windowId: t.windowId, index: t.index,
    title: s ? s.title : (t.title || ''),
    url: s ? s.url : (t.url || t.pendingUrl || ''),
    favIconUrl: s ? s.icon : (t.favIconUrl || ''),
    active: t.active, pinned: t.pinned, audible: !!t.audible, status: t.status,
    discarded: !!t.discarded, suspended: !!s, incognito: t.incognito,
    lastAccessed: t.lastAccessed || null, openedAt: times[t.id] || null,
  };
}

async function tabViews() {
  const times = await openedTimes();
  const tabs = await chrome.tabs.query({});
  const live = new Set(tabs.map(t => String(t.id)));
  let changed = false;
  for (const t of tabs) if (!times[t.id]) { times[t.id] = Date.now(); changed = true; }
  for (const k of Object.keys(times)) if (!live.has(k)) { delete times[k]; delete samples[k]; delete reports[k]; changed = true; }
  if (changed) chrome.storage.local.set({ opened: times });
  return tabs.map(t => view(t, times));
}

async function snapshot() {
  const tabs = await tabViews();
  return {
    type: 'snapshot',
    takenAt: Date.now(),
    tabs: tabs.map(t => ({
      id: t.id, windowId: t.windowId, index: t.index, title: t.title, url: t.url,
      active: t.active, pinned: t.pinned, discarded: t.discarded || t.suspended, audible: t.audible,
      incognito: t.incognito, lastAccessed: t.lastAccessed, openedAt: t.openedAt,
    })),
  };
}

function send(message) {
  if (!port) return;
  try { port.postMessage(message); } catch (e) { port = null; }
}

function sendSnapshotSoon() {
  clearTimeout(pending);
  pending = setTimeout(async () => send(await snapshot()), 400);
}

// --- what tabs cost --------------------------------------------------------------------------
const samples = {};   // tab id -> smoothed sample
const reports = {};   // tab id -> last raw report from the page
const injected = new Set();
let machine = null;

// Processor count and installed memory. Chrome may not have granted system.cpu / system.memory yet after an
// update of an unpacked extension, so each falls back instead of failing the pop-up.
async function machineInfo() {
  if (machine) return machine;
  const sys = chrome.system || {};
  const cpu = sys.cpu ? await sys.cpu.getInfo().catch(() => null) : null;
  const mem = sys.memory ? await sys.memory.getInfo().catch(() => null) : null;
  machine = {
    cores: (cpu && cpu.numOfProcessors) || navigator.hardwareConcurrency || 8,
    ramMB: mem ? mem.capacity / 1048576 : (lastRamBytes ? lastRamBytes / 1048576 : 8192),
  };
  if (!mem && !lastRamBytes) setTimeout(() => { machine = null; }, 10e3);   // try again once Sweep reports
  return machine;
}
let lastRamBytes = 0;

// Reads every frame's counter in one call and adds them up into one report for the tab.
async function read(tabId) {
  const res = await Promise.race([
    chrome.scripting.executeScript({ target: { tabId, allFrames: true }, func: () => (window.__sweepBrowserCare ? window.__sweepBrowserCare.report() : null) }).catch(() => null),
    new Promise(r => setTimeout(() => r(null), 500)),
  ]);
  const frames = (res || []).map(x => x && x.result).filter(Boolean);
  const topFrame = frames.find(f => f.top);
  if (!topFrame) return null;
  const sum = k => frames.reduce((n, f) => n + (f[k] || 0), 0);
  return {
    t: Date.now(), origin: topFrame.origin, heap: sum('heap'), nodes: sum('nodes'), videos: sum('videos'),
    canvasMB: sum('canvasMB'), imageMB: sum('imageMB'), blocked: sum('blocked'), bytes: sum('bytes'),
  };
}

async function measure(tabs) {
  const { cores } = await machineInfo();
  await Promise.all(tabs.map(async t => {
    if (t.discarded || t.suspended || !BC.isWeb(t.url) || t.status === 'loading') return;
    let r = await read(t.id);
    if (!r && !injected.has(t.id)) {
      injected.add(t.id);   // tabs open before Browser Care was added have no counter yet
      await chrome.scripting.executeScript({ target: { tabId: t.id, allFrames: true }, files: ['content.js'] }).catch(() => {});
      r = await read(t.id);
    }
    if (!r) return;
    const prev = reports[t.id];
    reports[t.id] = r;
    if (prev && prev.origin !== r.origin) { delete samples[t.id]; return; }   // the page reloaded or moved on
    samples[t.id] = BC.smooth(samples[t.id], BC.toSample(r, prev, cores));
  }));
}

async function state() {
  const tabs = await tabViews();
  await measure(tabs).catch(() => {});   // figures are optional: the list still shows without them
  const m = await machineInfo();
  const shared = BC.splitShared(samples, tabs);
  const est = {};
  for (const t of tabs) est[t.id] = BC.estimate(t, shared[t.id], m.cores);
  const order = await windowOrder();
  return { tabs, est, cores: m.cores, ramMB: m.ramMB, windows: order, connected: !!port };
}

// --- windows, most recently used first --------------------------------------------------------
async function windowOrder() {
  const s = await chrome.storage.session.get('windows').catch(() => ({}));
  const known = s.windows || [];
  const all = (await chrome.windows.getAll()).map(w => w.id);
  const cur = await chrome.windows.getLastFocused().catch(() => null);
  const order = [...new Set([...(cur ? [cur.id] : []), ...known, ...all])].filter(id => all.includes(id));
  return order;
}
chrome.windows.onFocusChanged.addListener(async id => {
  if (id === chrome.windows.WINDOW_ID_NONE) return;
  const s = await chrome.storage.session.get('windows');
  chrome.storage.session.set({ windows: [id, ...(s.windows || []).filter(w => w !== id)].slice(0, 50) });
});

// --- pause and resume ------------------------------------------------------------------------
async function suspend(ids) {
  let count = 0, freed = 0;
  const m = await machineInfo();
  for (const id of ids.slice(0, 500)) {
    const t = await chrome.tabs.get(id).catch(() => null);
    if (!t || !BC.isWeb(t.url) || BC.suspendedInfo(t.url, BASE)) continue;
    const e = BC.estimate(view(t, await openedTimes()), samples[id], m.cores);
    const ok = await Promise.race([
      chrome.tabs.update(id, { url: BC.suspendedURL(BASE, t), autoDiscardable: false }).then(() => true, () => false),
      new Promise(r => setTimeout(() => r(false), 1000)),
    ]);
    if (ok) { count++; freed += e.mb; delete samples[id]; delete reports[id]; }
  }
  return { count, freedMB: Math.round(freed) };
}

async function resume(ids) {
  let count = 0;
  for (const id of ids) {
    const t = await chrome.tabs.get(id).catch(() => null);
    if (!t) continue;
    const s = BC.suspendedInfo(t.url || '', BASE);
    if (s && BC.isWeb(s.url)) {
      await chrome.tabs.update(id, { url: s.url, autoDiscardable: true }).catch(() => {});
      count++;
    } else if (t.discarded) {
      await chrome.tabs.reload(id).catch(() => {});
      count++;
    }
  }
  return { count };
}

// --- Sweep's requests --------------------------------------------------------------------------
function newer(a, b) {
  const x = a.split('.').map(Number), y = b.split('.').map(Number);
  for (let i = 0; i < Math.max(x.length, y.length); i++) {
    if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) > (y[i] || 0);
  }
  return false;
}

let usageWaiters = [];

async function handle(message) {
  if (message.type === 'usage') {
    const w = usageWaiters; usageWaiters = [];
    w.forEach(r => r(message));
    return;
  }
  const ids = (message.tabIds || []).filter(Number.isInteger);
  switch (message.type) {
    case 'welcome':
      if (message.bundledExtensionVersion && newer(message.bundledExtensionVersion, chrome.runtime.getManifest().version)) {
        chrome.runtime.reload();   // an unpacked extension re-reads its folder, which Sweep has updated
      }
      break;
    case 'snapshot': break;
    case 'close': await chrome.tabs.remove(ids).catch(() => {}); break;
    case 'discard': await suspend(ids); break;
    case 'reload': await resume(ids); break;
    case 'focus': await focus(ids[0]); break;
  }
  send(await snapshot());
}

async function focus(id) {
  if (!Number.isInteger(id)) return;
  const t = await chrome.tabs.update(id, { active: true }).catch(() => null);
  if (t) await chrome.windows.update(t.windowId, { focused: true }).catch(() => {});
}

async function connect() {
  if (port) return;
  try {
    port = chrome.runtime.connectNative(HOST);
  } catch (e) { port = null; return; }
  port.onMessage.addListener(m => { handle(m); });
  port.onDisconnect.addListener(() => { void chrome.runtime.lastError; port = null; });
  send({ type: 'hello', protocol: PROTOCOL, extensionVersion: chrome.runtime.getManifest().version });
  send(await snapshot());
}

// Chrome's processor and memory come from Sweep's helper, which reads them from macOS. Five minutes of
// readings are kept for the pop-up's graph.
async function usage() {
  await connect();
  if (!port) return null;
  const u = await new Promise(resolve => {
    const timer = setTimeout(() => { usageWaiters = usageWaiters.filter(r => r !== done); resolve(null); }, 2500);
    const done = v => { clearTimeout(timer); resolve(v); };
    usageWaiters.push(done);
    send({ type: 'usage' });
  });
  if (!u) return null;
  if (u.ramBytes) lastRamBytes = u.ramBytes;
  const cores = u.cores || (await machineInfo()).cores;
  const cpu = (u.cpuPercent || 0) / cores;
  const s = await chrome.storage.session.get('history');
  let history = (s.history || []).filter(p => Date.now() - p.t < 5 * BC.MIN);
  const last = history[history.length - 1];
  if (!last || Date.now() - last.t >= 2900) history.push({ t: Date.now(), cpu });
  history = history.slice(-101);
  await chrome.storage.session.set({ history });
  return { cpu, memoryBytes: u.memoryBytes, ramBytes: u.ramBytes, history };
}

chrome.runtime.onMessage.addListener((m, sender, reply) => {
  if (sender.id !== chrome.runtime.id || !m) return false;
  const ids = (m.tabIds || []).filter(Number.isInteger);
  const run = p => { p.then(reply, () => reply(null)); return true; };
  switch (m.type) {
    case 'state': return run(state());
    case 'usage': return run(usage());
    case 'suspend': return run(suspend(ids));
    case 'resume': return run(resume(ids));
    case 'focus': return run(focus(ids[0]));
    case 'wake':   // the paused page's own Wake It Up button
      if (sender.tab) return run(resume([sender.tab.id]));
      return false;
    case 'openSweep': return run(connect().then(() => { send({ type: 'openSweep' }); return !!port; }));
  }
  return false;
});

for (const ev of [chrome.tabs.onCreated, chrome.tabs.onRemoved, chrome.tabs.onUpdated, chrome.tabs.onActivated,
                  chrome.tabs.onMoved, chrome.tabs.onAttached, chrome.tabs.onDetached, chrome.tabs.onReplaced]) {
  ev.addListener(sendSnapshotSoon);
}

// Pages open before Browser Care was added get its counter now.
chrome.runtime.onInstalled.addListener(async () => {
  connect();
  for (const t of await chrome.tabs.query({ url: ['http://*/*', 'https://*/*'] })) {
    if (t.discarded) continue;
    injected.add(t.id);
    chrome.scripting.executeScript({ target: { tabId: t.id, allFrames: true }, files: ['content.js'] }).catch(() => {});
  }
});
chrome.runtime.onStartup.addListener(connect);
// If Sweep's host is missing or quits, try again every minute (an open native port keeps this worker alive).
chrome.alarms.create('sweep-reconnect', { periodInMinutes: 1 });
chrome.alarms.onAlarm.addListener(a => { if (a.name === 'sweep-reconnect') connect(); });
connect();
