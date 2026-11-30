// Sweep Browser Care: shared rules for the pop-up, the background worker and the tests.
// Plain functions over plain tab objects, so they run the same in the service worker and the pop-up.
'use strict';

const BC = (() => {
  const MIN = 60e3, HOUR = 60 * MIN, DAY = 24 * HOUR;
  const SUSPENDED_PAGE = 'suspended.html';

  // --- addresses -----------------------------------------------------------------------------
  function isWeb(url) { return /^https?:\/\//i.test(url || ''); }
  function host(url) {
    try {
      const u = new URL(url);
      if (u.protocol === 'chrome-extension:') return 'chrome-extension';
      if (u.protocol === 'about:') return 'about';
      if (u.protocol === 'chrome:') return 'chrome';
      if (u.protocol === 'file:') return 'file';
      return u.hostname.replace(/^www\./, '');
    } catch (e) { return ''; }
  }
  // "mail.google.com" -> "google.com": hosts of one site sit together, the bare site first.
  function site(h) {
    const parts = (h || '').split('.');
    if (parts.length <= 2 || /^\d+$/.test(parts[parts.length - 1])) return h;
    const two = parts.slice(-2).join('.');
    if (/^(co|com|org|net|ac|gov|edu)\.[a-z]{2}$/.test(two)) return parts.slice(-3).join('.');
    return two;
  }
  function compareHosts(a, b) {
    if (a === b) return 0;
    const sa = site(a), sb = site(b);
    if (sa !== sb) return sa < sb ? -1 : 1;
    if (a === sa) return -1;
    if (b === sb) return 1;
    return a < b ? -1 : a > b ? 1 : 0;
  }

  // A paused tab shows Sweep's own page; its query keeps the original address, title and icon.
  function suspendedInfo(url, base) {
    if (!url || !url.startsWith(base + SUSPENDED_PAGE)) return null;
    try {
      const q = new URL(url).searchParams;
      return { url: q.get('u') || '', title: q.get('t') || '', icon: q.get('f') || '' };
    } catch (e) { return null; }
  }
  function suspendedURL(base, tab) {
    const q = new URLSearchParams({ u: tab.url || '', t: tab.title || '' });
    if (tab.favIconUrl && /^https?:/.test(tab.favIconUrl)) q.set('f', tab.favIconUrl);
    return base + SUSPENDED_PAGE + '?' + q.toString();
  }

  // --- figures -------------------------------------------------------------------------------
  function duration(ms) {
    ms = Math.max(0, ms || 0);
    if (ms < MIN) return 'now';
    if (ms < DAY) {
      const h = Math.floor(ms / HOUR), m = Math.floor((ms % HOUR) / MIN);
      return h ? (m ? `${h}h ${m}m` : `${h}h`) : `${m}m`;
    }
    return `${Math.floor(ms / DAY)}d`;
  }
  // Row memory: whole MB below 1 GB, then GB to one decimal.
  function rowMemory(mb) {
    if (mb == null || !isFinite(mb)) return '—';
    if (mb < 1024) return `${Math.max(1, Math.round(mb))} MB`;
    return `${(mb / 1024).toFixed(1)} GB`;
  }
  // Chrome Usage memory: binary units, MB with up to 1 decimal, GB with up to 2.
  function usageMemory(bytes) {
    if (bytes == null || !isFinite(bytes)) return '—';
    const mb = bytes / 1048576;
    if (mb < 1024) return `${trim(mb, 1)} MB`;
    return `${trim(mb / 1024, 2)} GB`;
  }
  function trim(v, d) { return String(Number(v.toFixed(d))); }
  function percent(v) { return v == null || !isFinite(v) ? '—' : `${v.toFixed(1)}%`; }
  function plural(n, one, many) { return `${n} ${n === 1 ? one : many}`; }
  function thresholdLabel(ms) {
    if (ms % DAY === 0) return `Open for ${plural(ms / DAY, 'day', 'days').replace(' ', '+ ')}`;
    if (ms % HOUR === 0) return `Open for ${plural(ms / HOUR, 'hour', 'hours').replace(' ', '+ ')}`;
    return `Open for ${plural(Math.round(ms / MIN), 'minute', 'minutes').replace(' ', '+ ')}`;
  }
  // Custom threshold, in whole days from 1 to 365.
  function parseDays(text) {
    const s = String(text == null ? '' : text).trim();
    if (!s) return { error: 'Enter a number of days.' };
    const n = Number(s);
    if (!isFinite(n)) return { error: `"${s}" is not a number.` };
    if (!Number.isInteger(n)) return { error: 'Use a whole number of days.' };
    if (n < 1) return { error: 'Use at least 1 day.' };
    if (n > 365) return { error: 'Use at most 365 days.' };
    return { ms: n * DAY };
  }

  // --- memory and processor estimates ---------------------------------------------------------
  // What a page of a site usually holds when it has not reported yet (MB).
  const SITE_FLOOR = [
    [500, ['figma.com']],
    [400, ['meet.google.com', 'youtube.com', 'twitch.tv']],
    [350, ['docs.google.com', 'mail.google.com', 'netflix.com', 'discord.com', 'slack.com', 'app.slack.com']],
    [300, ['drive.google.com', 'notion.so', 'notion.com', 'atlassian.net', 'facebook.com', 'instagram.com']],
    [250, ['linkedin.com', 'spotify.com', 'open.spotify.com', 'twitter.com', 'x.com']],
    [200, ['github.com', 'reddit.com', 'amazon.com']],
  ];
  function floorMB(url) {
    if (!url) return 20;
    if (/^chrome:/.test(url)) return 60;
    if (/^file:/.test(url)) return 60;
    if (/^chrome-extension:/.test(url)) return 40;
    if (/^about:/.test(url)) return 20;
    const h = host(url);
    for (const [mb, list] of SITE_FLOOR) {
      if (list.some(d => h === d || h.endsWith('.' + d))) return mb;
    }
    return 100;
  }
  // tab: {url, active, audible, discarded, status, suspended}; sample: page report or null.
  function estimate(tab, sample, cores) {
    if (tab.discarded) return { mb: 0, cpu: 0, net: 0, measured: false };
    if (tab.suspended) return { mb: 2, cpu: 0, net: 0, measured: false };
    if (sample) {
      const mb = 40 + sample.heapMB + sample.nodes * 0.001 + sample.mediaMB;
      return { mb, cpu: sample.cpu, net: sample.net || 0, measured: true };
    }
    let mb = floorMB(tab.url);
    if (tab.active) mb *= 1.3;
    if (tab.audible) mb *= 1.4;
    const cpu = (tab.audible ? 3 : tab.status === 'loading' ? 4 : tab.active ? 1 : 0.2) / Math.max(1, cores || 1);
    return { mb, cpu, net: 0, measured: false };
  }
  // Turns two page reports into a sample: heap, DOM nodes, media and the processor share since the last one.
  function toSample(report, prev, cores) {
    const heapMB = (report.heap || 0) / 1048576;
    const mediaMB = (report.videos || 0) * 25 + (report.canvasMB || 0) + (report.imageMB || 0);
    let cpu = 0, net = 0;
    if (prev && report.t > prev.t) {
      const dt = report.t - prev.t;
      const busy = Math.max(0, (report.blocked || 0) - (prev.blocked || 0));
      cpu = Math.min(100, (busy / dt) * 100) / Math.max(1, cores || 1);
      const bytes = Math.max(0, (report.bytes || 0) - (prev.bytes || 0));
      net = Math.min(100, (bytes / (dt / 1000)) / 12.5e6 * 100);
    }
    return { heapMB, nodes: report.nodes || 0, mediaMB, cpu, net };
  }
  function smooth(prev, next, alpha = 0.4) {
    if (!prev) return next;
    const out = { ...next };
    for (const k of ['heapMB', 'nodes', 'mediaMB', 'cpu', 'net']) out[k] = prev[k] + alpha * (next[k] - prev[k]);
    return out;
  }
  // Tabs of one site reporting the same heap share a renderer: split the heap between them.
  function splitShared(samples, tabs) {
    const groups = new Map();
    for (const t of tabs) {
      const s = samples[t.id];
      if (!s || !s.heapMB) continue;
      const key = host(t.url) + '|' + s.heapMB.toFixed(3);
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(t.id);
    }
    const out = { ...samples };
    for (const ids of groups.values()) {
      if (ids.length < 2) continue;
      for (const id of ids) out[id] = { ...out[id], heapMB: out[id].heapMB / ids.length };
    }
    return out;
  }
  // Ranking: share of the Mac's memory + processor + network. Network is never shown.
  function consumption(e, ramMB) { return (e.mb / (ramMB || 8192)) * 100 + e.cpu + (e.net || 0); }

  // --- lists ---------------------------------------------------------------------------------
  // Duplicates: the exact same address. Each set newest first; sets by size, then host, then address.
  function duplicateSets(tabs) {
    const by = new Map();
    for (const t of tabs) {
      if (!t.url) continue;
      if (!by.has(t.url)) by.set(t.url, []);
      by.get(t.url).push(t);
    }
    const sets = [...by.values()].filter(s => s.length > 1)
      .map(s => s.sort((a, b) => (b.openedAt || 0) - (a.openedAt || 0) || b.id - a.id));
    return sets.sort((a, b) => b.length - a.length || compareHosts(host(a[0].url), host(b[0].url)) || (a[0].url < b[0].url ? -1 : 1));
  }
  function duplicatesToClose(sets) { return sets.flatMap(s => s.slice(1)); }
  function oldTabs(tabs, now, threshold) {
    return tabs.filter(t => t.openedAt && now - t.openedAt >= threshold)
      .sort((a, b) => a.openedAt - b.openedAt || a.id - b.id);
  }
  function groupByDomain(tabs) {
    const m = new Map();
    for (const t of tabs) { const h = host(t.url) || '—'; if (!m.has(h)) m.set(h, []); m.get(h).push(t); }
    return [...m.entries()].sort((a, b) => a[0] === '—' ? 1 : b[0] === '—' ? -1 : compareHosts(a[0], b[0]))
      .map(([label, list]) => ({ label, tabs: list }));
  }
  // Window 1 is the most recently used window.
  function groupByWindow(tabs, windowOrder) {
    const m = new Map();
    for (const t of tabs) { if (!m.has(t.windowId)) m.set(t.windowId, []); m.get(t.windowId).push(t); }
    const ids = [...m.keys()].sort((a, b) => windowOrder.indexOf(a) - windowOrder.indexOf(b));
    return ids.map((id, i) => ({ label: `Window ${i + 1}`, tabs: m.get(id) }));
  }
  function matches(tab, q) {
    if (!q) return true;
    q = q.toLowerCase();
    return (tab.title || '').toLowerCase().includes(q) || (tab.url || '').toLowerCase().includes(q);
  }

  return {
    MIN, HOUR, DAY, isWeb, host, site, compareHosts, suspendedInfo, suspendedURL,
    duration, rowMemory, usageMemory, percent, plural, thresholdLabel, parseDays,
    floorMB, estimate, toSample, smooth, splitShared, consumption,
    duplicateSets, duplicatesToClose, oldTabs, groupByDomain, groupByWindow, matches,
  };
})();

if (typeof module !== 'undefined') module.exports = BC;
