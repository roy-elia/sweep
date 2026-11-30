// Sweep Browser Care's paused page: shows which page was here and brings it back.
'use strict';
(() => {
  const q = new URLSearchParams(location.search);
  const url = q.get('u') || '', title = q.get('t') || url;
  const icon = chrome.runtime.getURL('_favicon/?pageUrl=' + encodeURIComponent(url) + '&size=32');
  document.title = title;
  document.getElementById('icon').href = icon;
  document.getElementById('favicon').src = icon;
  document.getElementById('title').textContent = title || 'Untitled';
  document.getElementById('domain').textContent = BC.host(url);
  const wake = document.getElementById('wake');
  wake.disabled = !BC.isWeb(url);
  wake.addEventListener('click', () => {
    wake.disabled = true;
    chrome.runtime.sendMessage({ type: 'wake' }, r => {
      void chrome.runtime.lastError;
      if (!r || !r.count) location.replace(url);   // the worker was not reachable: go straight back
    });
  });
  // Going back stays here until the tab is woken, so Back does not skip past the paused page.
  history.pushState(null, '', location.href);
  addEventListener('popstate', () => history.pushState(null, '', location.href));
})();
