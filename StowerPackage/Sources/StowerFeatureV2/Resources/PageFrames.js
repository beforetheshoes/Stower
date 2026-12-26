// Runs in the page, and in each frame of it, before any of its own scripts.
//
// WebKit gives no animation frames to a page that is not on a screen, and a
// capture's never is. Charts that draw in one, as most do, stay empty. Here
// the page gets one for every "stower-frame" as well.
(() => {
  const request = window.requestAnimationFrame.bind(window);
  const cancel = window.cancelAnimationFrame.bind(window);
  const waiting = new Map();
  let last = 0;
  window.requestAnimationFrame = (callback) => {
    const id = ++last;
    const native = request((time) => {
      if (waiting.delete(id)) callback(time);
    });
    waiting.set(id, { callback, native });
    return id;
  };
  window.cancelAnimationFrame = (id) => {
    const frame = waiting.get(id);
    if (!frame) return;
    waiting.delete(id);
    cancel(frame.native);
  };
  const draw = () => {
    const time = performance.now();
    for (const [id, frame] of [...waiting]) {
      if (!waiting.delete(id)) continue;
      cancel(frame.native);
      try { frame.callback.call(window, time); } catch (error) { reportError(error); }
    }
  };
  document.addEventListener('stower-frame', draw);

  // A chart from another site is a page of its own, in a frame. It is told by
  // the page around it, and tells the frames in it.
  if (window === window.top) return;
  let isTold = false;
  window.addEventListener('message', (event) => {
    if (event.data !== 'stower-frame') return;
    event.stopImmediatePropagation();
    if (!isTold) {
      isTold = true;
      // A picture cannot be scrolled.
      const style = new CSSStyleSheet();
      style.replaceSync('* { scrollbar-width: none !important }');
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, style];
    }
    draw();
    for (const animation of document.getAnimations()) {
      if (isFinite(animation.effect?.getComputedTiming?.().endTime ?? Infinity)) {
        try { animation.finish(); } catch { /* It has no end to go to. */ }
      }
    }
    for (const frame of document.querySelectorAll('iframe')) frame.contentWindow?.postMessage('stower-frame', '*');
  });
})();
