// Sweep Browser Care: counts what this page costs, for Browser Care's worker to read. Runs no timers and
// sends nothing anywhere. It runs in every frame; a frame from another site lives in its own renderer, so it
// reports its own heap, while a same-site frame's heap is already in the page's.
(() => {
  if (window.__sweepBrowserCare) return;
  const top = window.top === window;
  let crossOrigin = false;
  if (!top) { try { void window.top.location.href; } catch (e) { crossOrigin = true; } }
  const ownsRenderer = top || crossOrigin;
  let blocked = 0, bytes = 0, peak = 0, measured = 0, measuring = false;

  const heapNow = () => (performance.memory ? performance.memory.usedJSHeapSize : 0);
  // The exact figure, where the page allows it; it arrives at the engine's next garbage collection.
  const measureExactly = () => {
    if (measuring || !ownsRenderer || !self.crossOriginIsolated || typeof performance.measureUserAgentSpecificMemory !== 'function') return;
    measuring = true;
    performance.measureUserAgentSpecificMemory().then(r => { measured = r.bytes || 0; measuring = false; }, () => { measuring = false; });
  };
  const watch = (type, cost) => {
    try {
      new PerformanceObserver(list => { for (const e of list.getEntries()) cost(e); }).observe({ type, buffered: true });
      return true;
    } catch (e) { return false; }
  };
  // Busy time: long animation frames where Chrome has them, else long tasks. A busy moment is also when
  // the heap moves, so its size is sampled there for the peak since the last report.
  const busy = e => { blocked += e.duration; if (ownsRenderer) peak = Math.max(peak, heapNow()); };
  if (!watch('long-animation-frame', busy)) watch('longtask', busy);
  // Network: bytes fetched. Cached loads count nothing; cross-origin loads with no size count about 32 KB.
  const count = e => {
    if (e.transferSize > 0) bytes += e.transferSize;
    else if (e.transferSize === 0 && e.decodedBodySize > 0) { /* served from cache */ }
    else bytes += 32 * 1024;
  };
  watch('resource', count);
  watch('navigation', count);

  window.__sweepBrowserCare = {
    report() {
      let canvasMB = 0, imageMB = 0;
      for (const c of document.getElementsByTagName('canvas')) canvasMB += (c.width * c.height * 4) / 1048576;
      for (const i of document.images) if (i.complete && i.naturalWidth) imageMB += (i.naturalWidth * i.naturalHeight * 4) / 1048576;
      const heap = ownsRenderer ? Math.max(peak, heapNow(), measured) : 0;
      peak = 0; measured = 0;
      measureExactly();
      return {
        top, ownsRenderer, origin: performance.timeOrigin, heap,
        nodes: document.getElementsByTagName('*').length,
        videos: document.getElementsByTagName('video').length,
        canvasMB, imageMB, blocked, bytes,
      };
    },
  };
})();
