// Runs in the page before any of its own scripts.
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
  document.addEventListener('stower-frame', () => {
    const time = performance.now();
    for (const [id, frame] of [...waiting]) {
      if (!waiting.delete(id)) continue;
      cancel(frame.native);
      try { frame.callback.call(window, time); } catch (error) { reportError(error); }
    }
  });
})();
