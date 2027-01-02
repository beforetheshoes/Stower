// Shows which passage of the page is being read aloud, and keeps it on screen.
//
// A passage is found by its words. The numbers on the page's blocks count the
// same things as the article's document only in some articles, and the page an
// original article is shown as has no numbers at all.
(() => {
  if (window.stowerSpeech) { return; }

  const NAME = 'stower-speech';
  // Spaces and punctuation differ between the page and the text that is read.
  const NOISE = /[^\p{L}\p{N}]+/gu;
  const words = (text) => text.replace(NOISE, '');

  // How far past the last passage the next one is normally found. Captions,
  // tables and code are on the page but are not read.
  const NEAR = 400;
  const FAR = 20000;
  // Words this many letters long are not in an article twice by accident.
  const TELLING = 24;
  // The list of related articles after the article, which is not read.
  const RELATED = '#stower-related';

  /// Where each passage is in the page's words, in order: [start, end], or
  /// null for one that is not there. A passage that is missing must not send
  /// the ones after it further down the page, so a distant match counts only
  /// if it is long, or the passage after it follows right behind.
  function align(page, passages) {
    const texts = passages.map(words);
    const found = [];
    let cursor = 0;

    function follows(index, end) {
      const next = texts[index + 1];
      return !!next && page.slice(end, end + next.length + NEAR).includes(next);
    }

    function locate(index) {
      const text = texts[index];
      if (!text) { return null; }
      const window = page.slice(cursor, cursor + FAR + text.length);
      for (let at = window.indexOf(text), tries = 0; at >= 0 && tries < 50; at = window.indexOf(text, at + 1), tries += 1) {
        const isNear = at <= (text.length >= 8 ? NEAR : 40);
        if (isNear || text.length >= TELLING * 2 || follows(index, cursor + at + text.length)) {
          return [cursor + at, cursor + at + text.length];
        }
      }
      if (text.length < TELLING) { return null; }
      const at = page.indexOf(text, cursor);
      if (at >= 0) { return [at, at + text.length]; }
      // Part of the sentence can differ, such as a number of a footnote.
      const start = window.indexOf(text.slice(0, TELLING));
      if (start < 0 || start > NEAR) { return null; }
      const tail = window.indexOf(text.slice(-12), start + TELLING);
      const end = tail >= 0 && tail - start < text.length * 1.5 ? tail + 12 : start + text.length;
      return [cursor + start, Math.min(cursor + end, page.length)];
    }

    for (let index = 0; index < texts.length; index += 1) {
      const place = locate(index);
      found.push(place);
      if (place) { cursor = place[1]; }
    }
    return found;
  }

  // The page's text nodes, each with where its words start among them all.
  let nodes = [];
  let places = new Map();
  let blocks = new Map();
  let key = null;
  let shown = null;
  let scrolledAt = -Infinity;
  const sheet = new CSSStyleSheet();
  // One for as long as the page is open. WebKit does not redraw the page when
  // a highlight is replaced by another: the last passage stays lit, and the
  // new one is not, until the page is scrolled.
  const highlight = window.Highlight ? new Highlight() : null;

  function read() {
    nodes = [];
    let page = '';
    const root = document.querySelector('#stower-reader-document, .stower-article') || document.body;
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, (node) => (
      node.parentElement.closest(`script, style, noscript, template, ${RELATED}`) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT
    ));
    const pieces = [];
    let length = 0;
    while (walker.nextNode()) {
      const text = words(walker.currentNode.data);
      if (!text) { continue; }
      nodes.push({ node: walker.currentNode, start: length, end: length + text.length });
      pieces.push(text);
      length += text.length;
    }
    page = pieces.join('');
    return page;
  }

  function prepare(newKey, passages) {
    const aligned = align(read(), passages.map((passage) => passage.text));
    places = new Map();
    blocks = new Map();
    passages.forEach((passage, index) => {
      blocks.set(passage.id, passage.block);
      if (aligned[index]) { places.set(passage.id, aligned[index]); }
    });
    key = newKey;
    shown = null;
  }

  /// The place in a text node of the letter at `position` in the page's words.
  function point(position, isEnd) {
    let low = 0;
    let high = nodes.length - 1;
    const letter = isEnd ? position - 1 : position;
    while (low < high) {
      const middle = (low + high) >> 1;
      if (nodes[middle].end <= letter) { low = middle + 1; } else { high = middle; }
    }
    const entry = nodes[low];
    if (!entry || !entry.node.isConnected) { return null; }
    let left = letter - entry.start;
    let offset = 0;
    for (const character of entry.node.data) {
      if (words(character)) {
        if (left < character.length) { return [entry.node, isEnd ? offset + character.length : offset]; }
        left -= character.length;
      }
      offset += character.length;
    }
    return null;
  }

  /// What to show for a passage: its words, or for an article whose pages are
  /// pictures, the page it is on.
  function target(id) {
    const place = places.get(id);
    if (!place) {
      return places.size === 0 ? document.querySelector(`[data-block-index="${Number(blocks.get(id))}"]`) : null;
    }
    const start = point(place[0], false);
    const end = point(place[1], true);
    if (!start || !end) { return null; }
    const range = document.createRange();
    range.setStart(start[0], start[1]);
    range.setEnd(end[0], end[1]);
    return range;
  }

  function isOnScreen(what, view) {
    const box = what.getBoundingClientRect();
    return box.height > 0 && box.bottom > view.top && box.top < innerHeight - view.bottom;
  }

  function bringIntoView(what, view) {
    const box = what.getBoundingClientRect();
    if (box.height === 0) { return; }
    const bottom = innerHeight - view.bottom;
    const height = bottom - view.top;
    if (box.top >= view.top + 8 && box.bottom <= bottom - 32) { return; }
    // Scrolled a good way at a time, so that the page mostly stands still.
    const lead = box.height > height * 0.7 ? 12 : height * 0.2;
    if (typeof window.stowerReleaseAnchor === 'function') { window.stowerReleaseAnchor(); }
    const isStill = document.hidden || matchMedia('(prefers-reduced-motion: reduce)').matches;
    scrollTo({ top: scrollY + box.top - view.top - lead, behavior: isStill ? 'auto' : 'smooth' });
    scrolledAt = performance.now();
  }

  function mark(what, color) {
    if (!highlight || !CSS.highlights) { return; }
    highlight.clear();
    if (!(what instanceof Range)) { return; }
    const rule = `::highlight(${NAME}) { background-color: ${color}; }`;
    if (sheet.stowerRule !== rule) {
      sheet.replaceSync(rule);
      sheet.stowerRule = rule;
    }
    if (!document.adoptedStyleSheets.includes(sheet)) {
      document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
    }
    if (!CSS.highlights.has(NAME)) { CSS.highlights.set(NAME, highlight); }
    highlight.add(what);
  }

  window.stowerSpeech = {
    align,

    /// Shows passage `id`. The page follows while the passage before it is
    /// still on screen: someone who has scrolled away is left where they are.
    /// Returns whether it follows, or null before `prepare`.
    show(wantedKey, id, view, color, mustFollow) {
      if (key !== wantedKey) { return null; }
      let what = target(id);
      if (!what && places.has(id)) { key = null; return null; }
      const isScrolling = performance.now() - scrolledAt < 900;
      const follows = mustFollow || !shown || isScrolling || isOnScreen(shown, view);
      if (!what) { return follows; }
      mark(what, color);
      if (follows) { bringIntoView(what, view); }
      shown = what;
      return follows;
    },

    prepare,

    /// The first passage that begins on screen, or null to read from the
    /// start: at the top of the page, and at its end, where there is nothing
    /// left to read.
    firstOnScreen(view) {
      const after = document.querySelector(RELATED)?.getBoundingClientRect().height ?? 0;
      const end = document.documentElement.scrollHeight - after - innerHeight;
      if (scrollY < 40 || scrollY > end - 40) { return null; }
      let cutOff = null;
      for (const id of places.keys()) {
        const box = target(id)?.getBoundingClientRect();
        if (!box || box.height === 0 || box.bottom <= view.top) { continue; }
        if (box.top >= innerHeight - view.bottom) { break; }
        if (box.top >= view.top - 4) { return id; }
        cutOff = id;
      }
      return cutOff;
    },

    clear() {
      shown = null;
      if (highlight) { highlight.clear(); }
    },
  };
})();
