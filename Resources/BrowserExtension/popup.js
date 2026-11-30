// Sweep Browser Care pop-up. Every element is built with DOM calls, never from markup strings: tab titles are page text.
'use strict';

const $ = id => document.getElementById(id);
const SVGNS = 'http://www.w3.org/2000/svg';
const PRESETS = [{ label: '6 hours', ms: 6 * BC.HOUR }, { label: '1 day', ms: BC.DAY }, { label: '3 days', ms: 3 * BC.DAY }];
const SORTS = [
  { id: 'usage', label: 'Resource Usage' },
  { id: 'age', label: 'Open Time' },
  { id: 'domain', label: 'Domain' },
  { id: 'window', label: 'Window' },
];

const ui = {
  data: null,              // {tabs, est, ramMB, cores, windows, connected}
  usage: null,             // {cpu, memoryBytes, history}
  usageMissSince: null,
  currentId: null,
  view: 'overview',
  expanded: null,          // null | 'dupes' | 'old'
  sort: 'usage',
  query: '',
  threshold: BC.DAY,
  top: { key: '', ids: [] },
  hoverTop: false,
  hiding: new Set(),       // tab ids on their way out
};

// --- small builders ---------------------------------------------------------------------------
function el(tag, props, ...kids) {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') e.className = v;
    else if (k === 'text') e.textContent = v;
    else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else e.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null && c !== false) e.append(c.nodeType ? c : document.createTextNode(String(c)));
  return e;
}
function icon(name) {
  const s = document.createElementNS(SVGNS, 'svg');
  s.setAttribute('viewBox', '0 0 16 16'); s.setAttribute('aria-hidden', 'true');
  const path = (d, extra = {}) => {
    const p = document.createElementNS(SVGNS, 'path');
    p.setAttribute('d', d);
    const attrs = { fill: 'none', stroke: 'currentColor', 'stroke-width': '1.8', 'stroke-linecap': 'round', 'stroke-linejoin': 'round', ...extra };
    for (const [k, v] of Object.entries(attrs)) p.setAttribute(k, v);
    s.append(p);
  };
  switch (name) {
    case 'close': path('M4 4l8 8M12 4l-8 8'); break;
    case 'pause': path('M5.5 3.5v9M10.5 3.5v9', { 'stroke-width': '2.2' }); break;
    case 'play': path('M5 3.2v9.6L12.6 8z', { fill: 'currentColor', 'stroke-width': '1' }); break;
    case 'more': for (const x of [3.5, 8, 12.5]) path(`M${x} 8h0.01`, { 'stroke-width': '2.6' }); break;
    case 'right': path('M6 3l5 5-5 5'); break;
    case 'down': path('M3 6l5 5 5-5'); break;
    case 'check': path('M3.5 8.5l3 3 6-7', { 'stroke-width': '2.2' }); break;
  }
  return s;
}
// Cards' pictures: a stacked-tabs drawing for duplicates and a clock-tab for old tabs.
function art(kind) {
  const s = document.createElementNS(SVGNS, 'svg');
  s.setAttribute('viewBox', '0 0 52 40'); s.setAttribute('class', 'art'); s.setAttribute('aria-hidden', 'true');
  const add = (tag, attrs) => { const n = document.createElementNS(SVGNS, tag); for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v); s.append(n); return n; };
  const defs = add('defs', {});
  const g = document.createElementNS(SVGNS, 'linearGradient');
  g.setAttribute('id', 'g-' + kind); g.setAttribute('x1', '0'); g.setAttribute('y1', '0'); g.setAttribute('x2', '0'); g.setAttribute('y2', '1');
  for (const [o, c] of [['0', kind === 'old' ? '#8aa0ff' : '#ff6fd8'], ['1', kind === 'old' ? '#5a3cff' : '#c52fd0']]) {
    const st = document.createElementNS(SVGNS, 'stop'); st.setAttribute('offset', o); st.setAttribute('stop-color', c); g.append(st);
  }
  defs.append(g);
  if (kind === 'dupes') {
    add('rect', { x: 14, y: 2, width: 34, height: 26, rx: 5, fill: '#fff', opacity: 0.35 });
    add('rect', { x: 4, y: 9, width: 38, height: 29, rx: 5, fill: '#f5f1ff' });
    add('rect', { x: 4, y: 9, width: 38, height: 8, rx: 4, fill: `url(#g-${kind})` });
    for (const x of [8, 12, 16]) add('circle', { cx: x, cy: 13, r: 1.3, fill: '#fff' });
    add('rect', { x: 9, y: 22, width: 20, height: 3, rx: 1.5, fill: '#d9cdfa' });
    add('rect', { x: 9, y: 28, width: 14, height: 3, rx: 1.5, fill: '#e6dcfb' });
  } else {
    add('rect', { x: 4, y: 6, width: 38, height: 30, rx: 5, fill: '#f5f1ff' });
    add('rect', { x: 4, y: 6, width: 38, height: 8, rx: 4, fill: `url(#g-${kind})` });
    for (const x of [8, 12, 16]) add('circle', { cx: x, cy: 10, r: 1.3, fill: '#fff' });
    add('circle', { cx: 38, cy: 28, r: 10, fill: `url(#g-${kind})` });
    add('path', { d: 'M38 22v6l4 2.5', stroke: '#fff', 'stroke-width': 2, fill: 'none', 'stroke-linecap': 'round' });
  }
  return s;
}
function favicon(url) {
  return chrome.runtime.getURL('_favicon/?pageUrl=' + encodeURIComponent(url || '') + '&size=32');
}
function tabTitle(t) {
  if (/^chrome:\/\/(newtab|new-tab-page)/.test(t.url || '')) return 'New tab';
  return t.title || 'Untitled';
}
const canPause = t => BC.isWeb(t.url) && !t.suspended && !t.discarded;
const canResume = t => t.suspended || t.discarded;

// --- talking to the worker -----------------------------------------------------------------------
function ask(type, extra = {}) {
  return new Promise(resolve => chrome.runtime.sendMessage({ type, ...extra }, r => { void chrome.runtime.lastError; resolve(r); }));
}

// When the worker cannot answer (an older copy still running, or it failed), the pop-up lists the tabs itself
// with typical figures, and asks Chrome to reload Browser Care if the worker is out of date.
async function localState() {
  const [tabs, s, wins] = await Promise.all([chrome.tabs.query({}), chrome.storage.local.get('opened'), chrome.windows.getAll()]);
  const base = chrome.runtime.getURL('');
  const opened = s.opened || {};
  const views = tabs.map(t => {
    const p = BC.suspendedInfo(t.url || '', base);
    return { id: t.id, windowId: t.windowId, index: t.index, title: p ? p.title : (t.title || ''), url: p ? p.url : (t.url || t.pendingUrl || ''),
      favIconUrl: '', active: t.active, pinned: t.pinned, audible: !!t.audible, status: t.status, discarded: !!t.discarded,
      suspended: !!p, incognito: t.incognito, openedAt: opened[t.id] || null };
  });
  const cores = navigator.hardwareConcurrency || 8;
  const est = {};
  for (const t of views) est[t.id] = BC.estimate(t, null, cores);
  return { tabs: views, est, cores, ramMB: 8192, windows: wins.map(w => w.id), connected: false };
}
let reloadAsked = false;
async function workerOutOfDate() {
  const onDisk = await fetch(chrome.runtime.getURL('manifest.json')).then(r => r.json()).catch(() => null);
  return onDisk && onDisk.version !== chrome.runtime.getManifest().version;
}

async function refresh() {
  let [data, cur] = await Promise.all([ask('state'), chrome.tabs.query({ active: true, lastFocusedWindow: true })]);
  if (!data) {
    if (!reloadAsked && await workerOutOfDate()) { reloadAsked = true; chrome.runtime.reload(); return; }
    data = await localState().catch(() => null);
  }
  if (!data) return;
  ui.data = data;
  ui.currentId = cur[0] ? cur[0].id : null;
  // An open menu or the Settings page is left alone; the figures catch up when it closes.
  if (document.querySelector('.menu:not([hidden])') || ui.view === 'settings') { $('tab-count').textContent = String(visibleTabs().length); return; }
  render();
}

async function refreshUsage() {
  const u = await ask('usage');
  if (u) { ui.usage = u; ui.usageMissSince = null; }
  else if (!ui.usageMissSince) ui.usageMissSince = Date.now();
  setDot(u ? 'on' : (ui.usage || Date.now() - ui.usageMissSince < 3000 ? 'wait' : 'off'));
  renderUsage();
}

function setDot(state) {
  const d = $('dot');
  d.hidden = false;
  d.className = 'dot ' + state;
  d.title = state === 'on' ? 'Connected to Sweep' : state === 'wait' ? 'Connecting to Sweep' : 'Not connected to Sweep';
}

// --- what each tab costs ------------------------------------------------------------------------
const est = t => (ui.data && ui.data.est[t.id]) || BC.estimate(t, null, 8);
const score = t => BC.consumption(est(t), ui.data.ramMB);
const byUsage = (a, b) => score(b) - score(a) || a.index - b.index;
const age = t => (t.openedAt ? Date.now() - t.openedAt : 0);
const visibleTabs = () => (ui.data ? ui.data.tabs.filter(t => !ui.hiding.has(t.id)) : []);

// --- rows -----------------------------------------------------------------------------------------
function actButton(kind, label, onClick) {
  return el('button', { class: 'act', 'aria-label': label, title: label, onclick: e => { e.stopPropagation(); onClick(); } }, icon(kind));
}
function rowActions(t, { pause = true } = {}) {
  const acts = el('span', { class: 'acts' });
  if (pause && canResume(t)) acts.append(actButton('play', 'Resume', () => resumeTabs([t.id])));
  else if (pause && canPause(t)) acts.append(actButton('pause', 'Pause', () => pauseTabs([t.id])));
  acts.append(actButton('close', 'Close', () => closeTabs([t.id])));
  return acts;
}
function tile(t) {
  return el('span', { class: 'tile' }, el('img', { src: favicon(t.url), alt: '' }), t.suspended || t.discarded ? el('span', { class: 'paused', title: 'Paused' }) : null);
}
// meta: subtitle text or null; figure: trailing text; extra: element shown before the figure.
function row(t, { meta, figure, extra, slim, pause = true } = {}) {
  const r = el('div', {
    class: 'row' + (slim ? ' slim' : '') + (t.suspended || t.discarded ? ' paused-row' : ''),
    role: 'listitem', tabindex: '0', 'data-id': t.id,
    onclick: () => focusTab(t.id),
    onkeydown: e => { if (e.key === 'Enter') focusTab(t.id); },
  },
    tile(t),
    el('span', { class: 'name' }, el('div', { class: 'title', text: tabTitle(t), title: tabTitle(t) }), meta != null ? el('div', { class: 'meta', text: meta }) : null),
    el('span', { class: 'trail' }, extra || null, el('span', { class: 'figure', text: figure }), rowActions(t, { pause })));
  return r;
}
const hostAge = t => `${BC.host(t.url) || '—'} · ${BC.duration(age(t))}`;

// --- Overview ----------------------------------------------------------------------------------------
function renderCurrent() {
  const box = $('current');
  box.replaceChildren();
  const t = ui.data.tabs.find(x => x.id === ui.currentId);
  box.hidden = !t || !!ui.expanded;
  if (!t || ui.expanded) return;
  const others = ui.data.tabs.filter(x => x.id !== t.id);
  const pausable = others.filter(canPause), resumable = others.filter(canResume);
  const menu = el('ul', { class: 'menu', role: 'menu', 'aria-label': 'Pause or resume all other tabs', hidden: true },
    el('li', { role: 'menuitem', tabindex: '-1', 'aria-disabled': pausable.length ? null : 'true', text: 'Pause all other tabs',
      onclick: e => { e.stopPropagation(); if (pausable.length) { closeMenus(); pauseTabs(pausable.map(x => x.id)); } } }),
    el('li', { role: 'menuitem', tabindex: '-1', 'aria-disabled': resumable.length ? null : 'true', text: 'Resume all other tabs',
      onclick: e => { e.stopPropagation(); if (resumable.length) { closeMenus(); resumeTabs(resumable.map(x => x.id)); } } }));
  menu.style.right = '8px'; menu.style.top = '46px';
  const more = el('button', { class: 'act', 'aria-label': 'Pause or resume all other tabs', title: 'Pause or resume all other tabs', 'aria-haspopup': 'menu',
    onclick: e => { e.stopPropagation(); const open = menu.hidden; closeMenus(); menu.hidden = !open; box.classList.toggle('menu-open', open); } }, icon('more'));
  const acts = el('span', { class: 'acts' }, more);
  if (canPause(t)) acts.append(actButton('pause', 'Pause', () => pauseTabs([t.id])));
  else if (canResume(t)) acts.append(actButton('play', 'Resume', () => resumeTabs([t.id])));
  acts.append(actButton('close', 'Close', () => closeTabs([t.id])));
  box.append(
    tile(t),
    el('span', { class: 'name' }, el('div', { class: 'label', text: 'Current Tab' }), el('div', { class: 'title', text: tabTitle(t), title: tabTitle(t) })),
    el('span', { class: 'trail' }, el('span', { class: 'figure', text: BC.rowMemory(est(t).mb) }), acts),
    menu);
}

function topConsumers() {
  const cands = visibleTabs().filter(t => !t.suspended && !t.discarded);
  const key = cands.map(t => t.id).sort((a, b) => a - b).join(',');
  const listed = ui.top.ids.filter(id => cands.some(t => t.id === id));
  const lost = listed.length !== ui.top.ids.length;
  if (lost || (key !== ui.top.key && !ui.hoverTop) || !ui.top.ids.length) {
    let ranked = cands.slice().sort(byUsage).slice(0, 4);
    if (!ranked.length) {
      const fallback = visibleTabs().find(t => t.id === ui.currentId) || visibleTabs()[0];
      ranked = fallback ? [fallback] : [];
    }
    ui.top = { key, ids: ranked.map(t => t.id) };
  }
  return ui.top.ids.map(id => visibleTabs().find(t => t.id === id)).filter(Boolean);
}

function topCard() {
  const rows = topConsumers();
  const pausable = rows.filter(canPause);
  const card = el('section', { class: 'card', id: 'top-card',
    onmouseenter: () => { ui.hoverTop = true; }, onmouseleave: () => { ui.hoverTop = false; },
    onfocusin: () => { ui.hoverTop = true; }, onfocusout: () => { ui.hoverTop = false; } },
    el('div', { class: 'usage', id: 'usage' }),
    el('div', { class: 'section-head' },
      el('span', { class: 'ttl' }, 'Top Consumers', el('button', { class: 'info', text: 'i', 'aria-label': 'Tabs ranked by estimated resource consumption', title: 'Tabs ranked by estimated resource consumption' })),
      el('span', { class: 'caption', text: 'Memory' })),
    el('div', { class: 'body', role: 'list' }, rows.map(t => row(t, { meta: hostAge(t), figure: BC.rowMemory(est(t).mb) }))),
    el('div', { class: 'foot' }, el('button', { class: 'wide', disabled: !pausable.length,
      text: rows.length === 1 ? 'Pause This Tab' : 'Pause These Tabs',
      onclick: () => pauseTabs(pausable.map(t => t.id)) })));
  return card;
}

// A closed card: picture, title and subtitle, then the count in large type. Empty cards show a check instead
// of the chevron and say so in the large line.
function closedCard(kind, title, sub, big, empty, onOpen) {
  const mark = empty ? el('span', { class: 'check', 'aria-hidden': 'true' }, icon('check')) : el('span', { class: 'chev' }, icon('right'));
  return el('section', { class: `card closed ${kind}` + (empty ? ' empty-card' : ''), id: kind + '-card', role: 'button', tabindex: '0', 'aria-expanded': 'false',
    'aria-label': `${title}: ${big}`,
    onclick: onOpen, onkeydown: e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onOpen(); } } },
    art(kind), el('span', { class: 'heading' }, el('div', { class: 'ttl', text: title }), el('div', { class: 'sub', text: sub })), mark,
    el('div', { class: 'big-count', text: big }));
}
function openCard(kind, title, sub, body, footLabel, onFoot, footTitle, footDisabled) {
  return el('section', { class: 'card open', id: kind + '-card' },
    el('div', { class: 'head', role: 'button', tabindex: '0', 'aria-expanded': 'true', onclick: collapse, onkeydown: e => { if (e.key === 'Enter') collapse(); } },
      el('span', {}, el('div', { class: 'ttl', text: title }), el('div', { class: 'sub', text: sub })), el('span', { class: 'chev' }, icon('down'))),
    el('div', { class: 'body' }, body),
    el('div', { class: 'foot' }, el('button', { class: 'wide', text: footLabel, title: footTitle || null, disabled: !!footDisabled, onclick: onFoot })));
}
function collapse() { ui.expanded = null; render(); $('overview').scrollTop = 0; }
function expand(kind) { ui.expanded = kind; render(); $('overview').scrollTop = 0; }

function dupesCard() {
  const sets = BC.duplicateSets(visibleTabs());
  const tabs = sets.reduce((n, s) => n + s.length, 0);
  const domains = new Set(sets.map(s => BC.host(s[0].url))).size;
  if (ui.expanded !== 'dupes') {
    return closedCard('dupes', 'Duplicate Tabs', BC.plural(domains, 'domain', 'domains'),
      sets.length ? BC.plural(tabs, 'tab', 'tabs') : 'No duplicate tabs', !sets.length, () => expand('dupes'));
  }
  const body = sets.length ? sets.map((s, i) => el('div', { class: 'group' },
    i ? el('div', { class: 'divider' }) : null,
    el('div', { class: 'group-head' }, el('span', { class: 'lbl' }, BC.host(s[0].url) || '—', el('span', { class: 'n', text: s.length })),
      el('button', { class: 'close-group', text: 'Close Group', onclick: () => closeTabs(s.slice(1).map(t => t.id)) })),
    s.map((t, j) => row(t, { slim: true, figure: BC.duration(age(t)), extra: j === 0 ? el('span', { class: 'newest', text: 'Newest' }) : null }))))
    : el('div', { class: 'empty' }, el('div', { class: 'big', text: 'No duplicate tabs' }));
  return openCard('dupes', 'Duplicate Tabs', sets.length ? `${BC.plural(domains, 'domain', 'domains')} · ${BC.plural(tabs, 'tab', 'tabs')}` : 'No duplicate tabs',
    body, 'Close All Duplicates', () => closeTabs(BC.duplicatesToClose(sets).map(t => t.id)), 'Keeps the newest tab open and closes the rest', !sets.length);
}

function oldCard() {
  const old = BC.oldTabs(visibleTabs(), Date.now(), ui.threshold);
  const label = BC.thresholdLabel(ui.threshold);
  if (ui.expanded !== 'old') {
    return closedCard('old', 'Old Tabs', label, old.length ? BC.plural(old.length, 'tab', 'tabs') : 'No old tabs', !old.length, () => expand('old'));
  }
  const body = old.length ? old.map(t => row(t, { meta: BC.host(t.url) || '—', figure: BC.duration(age(t)) }))
    : el('div', { class: 'empty' }, el('div', { class: 'big', text: 'No old tabs' }), el('div', { text: label }));
  return openCard('old', 'Old Tabs', old.length ? `${label} · ${BC.plural(old.length, 'tab', 'tabs')}` : label,
    body, 'Close All Old Tabs', () => closeTabs(old.map(t => t.id)), null, !old.length);
}

function renderOverview() {
  renderCurrent();
  const cards = $('cards');
  if (ui.expanded === 'dupes') cards.replaceChildren(dupesCard());
  else if (ui.expanded === 'old') cards.replaceChildren(oldCard());
  else {
    cards.replaceChildren(topCard(), dupesCard(), oldCard());
  }
  renderUsage();
}

// --- Chrome Usage --------------------------------------------------------------------------------------
function renderUsage() {
  const box = $('usage');
  if (!box) return;
  const u = ui.usage;
  const missing = !u && ui.usageMissSince && Date.now() - ui.usageMissSince >= 3000;
  if (missing) {
    box.replaceChildren(el('div', { class: 'ttl', text: 'Chrome Usage' }),
      el('div', { class: 'placeholder' },
        el('div', {}, el('div', { class: 'ttl', text: 'Connect Sweep' }), el('div', { class: 'caption', text: 'Sweep measures Chrome’s processor and memory use for this card.' })),
        el('a', { text: 'Open Sweep ↗', role: 'link', tabindex: '0', onclick: openSweep })));
    return;
  }
  const cpu = u ? u.cpu : null;
  const warn = cpu != null && Number(cpu.toFixed(1)) >= 20;
  const canvas = el('canvas', { 'aria-hidden': 'true' });
  box.replaceChildren(
    el('div', { class: 'ttl', text: 'Chrome Usage' }),
    el('div', { class: 'line', 'aria-label': `CPU usage: ${BC.percent(cpu)}, memory usage: ${BC.usageMemory(u && u.memoryBytes)}` },
      el('span', { class: 'k', text: 'CPU' }), el('span', { class: 'v' + (warn ? ' warn' : ''), text: BC.percent(cpu) }),
      el('span', { class: 'sep' }),
      el('span', { class: 'k', text: 'Memory' }), el('span', { class: 'v', text: BC.usageMemory(u && u.memoryBytes) })),
    canvas);
  requestAnimationFrame(() => drawGraph(canvas, (u && u.history) || []));
}

// Five minutes of Chrome's processor use: blue line, amber where it reaches 20%, a dot on the newest reading.
function drawGraph(canvas, history) {
  const dpr = devicePixelRatio || 1, w = canvas.clientWidth, h = canvas.clientHeight;
  if (!w) return;
  canvas.width = w * dpr; canvas.height = h * dpr;
  const g = canvas.getContext('2d');
  g.scale(dpr, dpr);
  const now = Date.now(), span = 5 * BC.MIN;
  const pts = history.filter(p => now - p.t <= span);
  const top = Math.max(20, ...pts.map(p => p.cpu)) * 1.25;
  const x = t => w - 8 - ((now - t) / span) * (w - 8);
  const y = v => h - 2 - (Math.min(v, top) / top) * (h - 10);
  g.strokeStyle = 'rgba(128, 147, 255, 0.9)';
  g.lineWidth = 1.5;
  if (pts.length < 2) {
    g.beginPath(); g.moveTo(0, h - 2); g.lineTo(w - 8, pts.length ? y(pts[0].cpu) : h - 2); g.stroke();
  } else {
    const fill = g.createLinearGradient(0, 0, 0, h);
    fill.addColorStop(0, 'rgba(128, 147, 255, 0.35)'); fill.addColorStop(1, 'rgba(128, 147, 255, 0)');
    g.beginPath(); g.moveTo(0, h); g.lineTo(0, y(pts[0].cpu)); g.lineTo(x(pts[0].t), y(pts[0].cpu));
    for (const p of pts) g.lineTo(x(p.t), y(p.cpu));
    g.lineTo(x(pts[pts.length - 1].t), h); g.closePath(); g.fillStyle = fill; g.fill();
    g.beginPath(); g.moveTo(0, y(pts[0].cpu)); g.lineTo(x(pts[0].t), y(pts[0].cpu)); g.stroke();
    for (let i = 1; i < pts.length; i++) {
      const a = pts[i - 1], b = pts[i];
      g.strokeStyle = a.cpu >= 20 || b.cpu >= 20 ? '#efba17' : '#8093ff';
      g.beginPath(); g.moveTo(x(a.t), y(a.cpu)); g.lineTo(x(b.t), y(b.cpu)); g.stroke();
    }
  }
  const last = pts[pts.length - 1];
  if (last) {
    g.fillStyle = last.cpu >= 20 ? '#efba17' : '#8093ff';
    g.beginPath(); g.arc(x(last.t), y(last.cpu), 3, 0, Math.PI * 2); g.fill();
  }
}

// --- All Tabs ------------------------------------------------------------------------------------------
function renderAll() {
  const list = $('list');
  const tabs = visibleTabs().filter(t => BC.matches(t, ui.query));
  $('col-right').textContent = ui.sort === 'age' ? 'Open For' : 'Memory';
  if (!tabs.length) {
    list.replaceChildren(el('div', { class: 'empty' }, searchArt(),
      el('div', { class: 'big', text: ui.query ? 'No tabs found' : 'No tabs' }),
      ui.query ? el('div', { text: 'Try a different search' }) : null));
    return;
  }
  const figure = t => (ui.sort === 'age' ? BC.duration(age(t)) : BC.rowMemory(est(t).mb));
  if (ui.sort === 'usage' || ui.sort === 'age') {
    const sorted = tabs.slice().sort(ui.sort === 'age' ? (a, b) => (a.openedAt || 0) - (b.openedAt || 0) || a.id - b.id : byUsage);
    list.replaceChildren(...sorted.map(t => row(t, { meta: ui.sort === 'usage' ? hostAge(t) : (BC.host(t.url) || '—'), figure: figure(t) })));
    return;
  }
  const groups = ui.sort === 'domain' ? BC.groupByDomain(tabs) : BC.groupByWindow(tabs, ui.data.windows);
  list.replaceChildren(...groups.map(gr => el('div', { class: 'group', role: 'group', 'aria-label': gr.label },
    el('div', { class: 'group-head' },
      el('span', { class: 'lbl' }, gr.label, el('span', { class: 'n', text: gr.tabs.length })),
      el('button', { class: 'close-group', text: 'Close Group', onclick: () => closeTabs(gr.tabs.map(t => t.id)) })),
    gr.tabs.slice().sort(byUsage).map(t => row(t, { meta: BC.host(t.url) || '—', figure: figure(t) })))));
}
function searchArt() {
  const s = document.createElementNS(SVGNS, 'svg');
  s.setAttribute('viewBox', '0 0 80 80'); s.setAttribute('aria-hidden', 'true');
  const add = (tag, attrs) => { const n = document.createElementNS(SVGNS, tag); for (const [k, v] of Object.entries(attrs)) n.setAttribute(k, v); s.append(n); };
  add('rect', { x: 10, y: 16, width: 48, height: 40, rx: 8, fill: 'rgba(255,255,255,0.12)' });
  add('rect', { x: 10, y: 16, width: 48, height: 10, rx: 5, fill: 'rgba(255,255,255,0.2)' });
  add('circle', { cx: 52, cy: 50, r: 13, fill: 'none', stroke: '#8093ff', 'stroke-width': 5 });
  add('path', { d: 'M61 59l9 9', stroke: '#8093ff', 'stroke-width': 6, 'stroke-linecap': 'round' });
  return s;
}

function renderSortMenu() {
  const m = $('sort-menu');
  m.replaceChildren(...SORTS.map(s => el('li', { role: 'menuitemradio', tabindex: '-1', 'aria-checked': String(ui.sort === s.id), text: s.label,
    onclick: e => { e.stopPropagation(); ui.sort = s.id; chrome.storage.local.set({ sortMode: s.id }); closeMenus(); render(); } })));
}

// --- Settings --------------------------------------------------------------------------------------------
function renderSettings() {
  const preset = PRESETS.find(p => p.ms === ui.threshold);
  const custom = !preset || $('custom-row').dataset.forced === '1';
  const list = $('threshold');
  list.replaceChildren(...PRESETS.map(p => el('li', { role: 'radio', tabindex: '0', 'aria-checked': String(!custom && p.ms === ui.threshold), text: p.label,
    onclick: () => setThreshold(p.ms, false), onkeydown: e => { if (e.key === 'Enter' || e.key === ' ') setThreshold(p.ms, false); } })),
    el('li', { role: 'radio', tabindex: '0', 'aria-checked': String(custom), text: 'Custom',
      onclick: () => { $('custom-row').dataset.forced = '1'; renderSettings(); $('custom-days').focus(); } }));
  $('custom-row').hidden = !custom;
  if (custom && document.activeElement !== $('custom-days')) $('custom-days').value = String(Math.round(ui.threshold / BC.DAY));
}
function setThreshold(ms, fromCustom) {
  ui.threshold = ms;
  chrome.storage.local.set({ oldThresholdMs: ms });
  if (!fromCustom) { delete $('custom-row').dataset.forced; $('custom-error').hidden = true; $('custom-days').classList.remove('bad'); }
  renderSettings();
}

// --- actions ------------------------------------------------------------------------------------------------
async function focusTab(id) {
  await ask('focus', { tabIds: [id] });
  window.close();
}

function animateOut(ids) {
  for (const id of ids) {
    for (const r of document.querySelectorAll(`.row[data-id="${id}"]`)) r.classList.add('leaving');
  }
  return new Promise(r => setTimeout(r, 180));
}

async function closeTabs(ids) {
  ids = [...new Set(ids)];
  if (!ids.length) return;
  await animateOut(ids);
  ids.forEach(id => ui.hiding.add(id));
  const ok = await chrome.tabs.remove(ids).then(() => true, () => false);
  if (!ok) { ids.forEach(id => ui.hiding.delete(id)); toast('Action failed. Try again.'); refresh(); return; }
  const cleared = ui.expanded && !currentExpandedCount();
  setTimeout(() => toast(ids.length === 1 ? 'Tab closed.' : `${ids.length} tabs closed.`, () => undoClose(ids.length)), cleared ? 520 : 0);
  await refresh();
  ids.forEach(id => ui.hiding.delete(id));
}
function currentExpandedCount() {
  if (ui.expanded === 'dupes') return BC.duplicateSets(visibleTabs()).length;
  if (ui.expanded === 'old') return BC.oldTabs(visibleTabs(), Date.now(), ui.threshold).length;
  return 1;
}
async function undoClose(n) {
  const recent = await chrome.sessions.getRecentlyClosed({ maxResults: 25 });
  const tabs = recent.filter(s => s.tab).slice(0, n);
  for (const s of tabs.reverse()) await chrome.sessions.restore(s.tab.sessionId).catch(() => {});
  refresh();
}

async function pauseTabs(ids) {
  if (!ids.length) return;
  for (const id of ids) for (const r of document.querySelectorAll(`.row[data-id="${id}"]`)) r.classList.add('pending');
  const r = await ask('suspend', { tabIds: ids });
  if (!r) { toast('Action failed. Try again.'); refresh(); return; }
  const base = r.count === 1 ? 'Tab paused.' : `${r.count} tabs paused.`;
  toast(r.freedMB > 0 ? `${base} ~${r.freedMB} MB freed.` : base);
  ui.top.ids = [];   // the paused tabs leave Top Consumers
  setTimeout(refresh, 300);
}

async function resumeTabs(ids) {
  if (!ids.length) return;
  const r = await ask('resume', { tabIds: ids });
  if (!r) { toast('Action failed. Try again.'); return; }
  toast(r.count === 1 ? 'Tab resumed' : `${r.count} tabs resumed.`);
  setTimeout(refresh, 300);
}

function openSweep() { ask('openSweep'); }

let toastTimer = null;
function toast(text, undo) {
  const t = $('toast');
  $('toast-text').textContent = text;
  const u = $('toast-undo');
  u.hidden = !undo;
  u.onclick = undo ? () => { t.hidden = true; undo(); } : null;
  t.classList.remove('fade');
  t.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { t.classList.add('fade'); setTimeout(() => { t.hidden = true; }, 150); }, undo ? 5000 : 3000);
}

function closeMenus() {
  for (const m of document.querySelectorAll('.menu')) m.hidden = true;
  $('sort').setAttribute('aria-expanded', 'false');
  const c = $('current'); if (c) c.classList.remove('menu-open');
}

// --- frame ---------------------------------------------------------------------------------------------------
function render() {
  if (!ui.data) return;
  $('tab-count').textContent = String(visibleTabs().length);
  for (const v of ['overview', 'all', 'settings']) $(v).hidden = ui.view !== v;
  document.body.classList.toggle('settings-open', ui.view === 'settings');
  for (const b of document.querySelectorAll('#toolbar [role=tab]')) b.setAttribute('aria-selected', String(b.dataset.view === ui.view));
  if (ui.view === 'overview') renderOverview();
  else if (ui.view === 'all') { renderAll(); renderSortMenu(); }
  else renderSettings();
}

function show(view) { ui.view = view; closeMenus(); render(); }

for (const b of document.querySelectorAll('#toolbar [role=tab]')) b.addEventListener('click', () => { ui.expanded = null; show(b.dataset.view); });
$('search').addEventListener('input', e => { ui.query = e.target.value.trim(); $('clear-search').hidden = !e.target.value; renderAll(); });
$('clear-search').addEventListener('click', () => { $('search').value = ''; ui.query = ''; $('clear-search').hidden = true; $('search').focus(); renderAll(); });
$('sort').addEventListener('click', e => { e.stopPropagation(); const m = $('sort-menu'); const open = m.hidden; closeMenus(); m.hidden = !open; $('sort').setAttribute('aria-expanded', String(open)); });
$('gear').addEventListener('click', () => show(ui.view === 'settings' ? 'overview' : 'settings'));
$('back').addEventListener('click', () => show('overview'));
$('show-sweep').addEventListener('click', openSweep);
$('settings-open-sweep').addEventListener('click', openSweep);
$('custom-days').addEventListener('input', e => {
  const r = BC.parseDays(e.target.value);
  $('custom-error').hidden = !r.error;
  $('custom-error').textContent = r.error || '';
  e.target.classList.toggle('bad', !!r.error);
  if (!r.error) setThreshold(r.ms, true);
});
document.addEventListener('click', closeMenus);
document.addEventListener('keydown', e => { if (e.key === 'Escape' && document.querySelector('.menu:not([hidden])')) { e.preventDefault(); closeMenus(); } });

// Tab changes re-render after 200 ms; figures refresh every 3 s and the list every 30 s.
let debounce = null;
const soon = () => { clearTimeout(debounce); debounce = setTimeout(refresh, 200); };
for (const ev of [chrome.tabs.onCreated, chrome.tabs.onRemoved, chrome.tabs.onUpdated, chrome.tabs.onActivated, chrome.tabs.onMoved,
                  chrome.tabs.onAttached, chrome.tabs.onDetached, chrome.tabs.onReplaced]) ev.addListener(soon);

(async () => {
  const s = await chrome.storage.local.get(['sortMode', 'oldThresholdMs']);
  if (SORTS.some(x => x.id === s.sortMode)) ui.sort = s.sortMode;
  if (Number.isFinite(s.oldThresholdMs) && s.oldThresholdMs > 0) ui.threshold = s.oldThresholdMs;
  setDot('wait');
  await refresh();
  refreshUsage();
  setInterval(refreshUsage, 3000);
  setInterval(refresh, 3000);
})();
