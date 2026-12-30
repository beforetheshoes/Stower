// Finds what a page draws with its own scripts and styles, shows each one so
// that it can be photographed, and puts the photographs in a copy of the
// page. Runs apart from the page's scripts, which see only the changes to
// the document.
(() => {
  if (globalThis.stowerFigures) return;

  const PROSE = 80;
  const OUTSIDE = 'nav, footer, aside, form, dialog, [role=dialog], [aria-modal=true], [role=navigation], '
    + '[role=banner], [aria-hidden=true] nav, [data-stower-hidden], body > header';
  const CONTROLS = 'button, input, select, textarea, label, [role=button], [role=slider], [role=tablist], [role=toolbar]';
  const MEDIA = 'img, picture, video, audio, iframe, object, embed, table, model-viewer';
  const NOT_ARTICLE = /(?<![a-z])(ads?|advert\w*|adslot|adunit|sponsor\w*|spinner|loader|loading|skeleton|shimmer|cookies?|consent|captcha|paywall|comments?|modal|popup|overlay|menu|newsletter|subscri\w*|terms|privacy)(?![a-z])/i;

  // Charts, maps and posts from other sites, which come in a frame. A player
  // is not one of them: a picture of it plays nothing.
  const PLAYER = /(^|\.)(youtube(-nocookie)?\.com|youtu\.be|vimeo\.com|dailymotion\.com|twitch\.tv|wistia\.(com|net)|brightcove\.net|jwplayer\.com|spotify\.com|soundcloud\.com|bandcamp\.com|podcasts\.apple\.com|music\.apple\.com|megaphone\.fm|simplecast\.com|acast\.com|libsyn\.com|buzzsprout\.com)$/i;
  const AD_HOST = /^(ads?|adclick|adserver)\.|(^|\.)(doubleclick\.net|googlesyndication\.com|googleadservices\.com|amazon-adsystem\.com|disqus\.com)$/i;

  const isEmbed = (el) => {
    if (el.localName !== 'iframe') return false;
    let address;
    try { address = new URL(el.src); } catch { return false; }
    if (!/^https?:$/.test(address.protocol) || PLAYER.test(address.hostname) || AD_HOST.test(address.hostname)) return false;
    if (/autoplay|encrypted-media/.test(el.allow) || NOT_ARTICLE.test(address.pathname)) return false;
    return !/^(3rd party ad content|advertisement)$/i.test((el.title || '').trim());
  };

  const clean = (text) => (text || '').replace(/\s+/g, ' ').trim();
  const textOf = (el) => clean(el instanceof HTMLElement ? el.innerText : el.textContent);
  const area = (box) => box.width * box.height;
  const isShown = (el) => el.checkVisibility({ visibilityProperty: true });
  const names = (el) => `${el.id} ${el.getAttribute('class') || ''}`;

  const isOutside = (el) => {
    if (el.closest(OUTSIDE)) return true;
    for (let node = el; node && !node.matches('body, main, article'); node = node.parentElement) {
      if (NOT_ARTICLE.test(names(node))) return true;
    }
    return false;
  };

  const proseIn = (el) => {
    let length = 0;
    for (const block of el.querySelectorAll('p, li, blockquote, dd')) {
      if (block.querySelector('p, li, blockquote, dd')) continue;
      const text = clean(block.textContent);
      if (text.length >= PROSE) length += text.length;
    }
    return length;
  };

  // MARK: The story behind a button

  // Shows the part of the page that holds most of the writing, when the page
  // keeps it hidden until a game is played or a button is pressed.
  const reveal = () => {
    const total = proseIn(document.body);
    if (total < 800) return false;
    for (const el of document.body.querySelectorAll('div, section, article, main')) {
      if (getComputedStyle(el).display !== 'none') continue;
      if (el.parentElement.closest('[hidden]') || !isShown(el.parentElement)) continue;
      const prose = proseIn(el);
      if (prose < 600 || prose <= (total - prose) * 1.5 || isOutside(el)) continue;
      el.hidden = false;
      el.style.setProperty('display', 'revert', 'important');
      if (getComputedStyle(el).display === 'none') el.style.setProperty('display', 'block', 'important');
      return true;
    }
    return false;
  };

  // MARK: Finding drawings

  const isPainted = (el) => {
    const style = getComputedStyle(el);
    const isClear = (color) => color === 'transparent' || /^rgba\(.*,\s*0\)$|\/\s*0\)$/.test(color);
    if (style.backgroundImage !== 'none' || !isClear(style.backgroundColor)) return true;
    return ['Top', 'Right', 'Bottom', 'Left'].some((side) =>
      parseFloat(style[`border${side}Width`]) > 0 && !isClear(style[`border${side}Color`]));
  };

  // Whether an inline drawing would look different without the page's style
  // sheets and scripts, which Reader View does without.
  const needsPage = (svg) => {
    if (svg.querySelector('foreignObject')) return true;
    const box = svg.getBoundingClientRect();
    const isLayered = [...svg.parentElement.children].some((other) => {
      if (other === svg || !isShown(other)) return false;
      const over = other.getBoundingClientRect();
      const width = Math.min(box.right, over.right) - Math.max(box.left, over.left);
      const height = Math.min(box.bottom, over.bottom) - Math.max(box.top, over.top);
      return width > 0 && height > 0 && width * height > area(over) / 4
        && (textOf(other) || other.matches('canvas, svg') || other.querySelector('canvas, svg'));
    });
    if (isLayered) return true;

    const host = document.createElement('div');
    host.style.cssText = `all: initial; position: absolute; left: -99999px; width: ${box.width}px`;
    host.style.color = getComputedStyle(svg).color;
    host.style.fontSize = getComputedStyle(svg.parentElement).fontSize;
    const bare = svg.cloneNode(true);
    for (const style of bare.querySelectorAll('style')) style.remove();
    for (const el of [bare, ...bare.querySelectorAll('[style]')]) el.removeAttribute('style');
    host.attachShadow({ mode: 'open' }).append(bare);
    document.body.append(host);
    try {
      const shapes = 'path, rect, circle, ellipse, line, polyline, polygon, text';
      const drawn = [...svg.querySelectorAll(shapes)].slice(0, 300);
      const plain = [...bare.querySelectorAll(shapes)];
      return drawn.some((el, index) => {
        const page = getComputedStyle(el);
        const alone = getComputedStyle(plain[index]);
        const isText = el.localName === 'text';
        return ['fill', 'stroke', 'strokeWidth', 'opacity', 'display', 'visibility', 'transform',
          ...(isText ? ['fontSize', 'textAnchor'] : [])].some((name) => {
          if (name === 'strokeWidth' && page.stroke === 'none' && alone.stroke === 'none') return false;
          return page[name] !== alone[name];
        });
      });
    } finally {
      host.remove();
    }
  };

  // Whether all of `el` can be replaced by a picture of it.
  const isDrawing = (el) => {
    if (!el || el.matches('html, body, main, article') || !isShown(el) || isOutside(el)) return false;
    const box = el.getBoundingClientRect();
    if (box.width < 100 || box.height < 60 || box.height > 3000) return false;
    for (const block of el.querySelectorAll('p, li, blockquote, dd, h1, h2')) {
      if (block.closest('figcaption')) continue;
      if (block.matches('h1, h2') || clean(block.textContent).length >= PROSE) return false;
    }
    if (textOf(el).length > 1000) return false;
    return ![...el.querySelectorAll(MEDIA)].some((media) => area(media.getBoundingClientRect()) > 4096);
  };

  // The whole figure around something drawn, with its labels.
  const drawingAround = (seed) => {
    if (seed.localName === 'iframe') return isDrawing(seed) ? seed : null;
    const figure = seed.closest('figure');
    if (isDrawing(figure)) return figure;
    if (!isDrawing(seed)) return null;
    let result = seed;
    while (isDrawing(result.parentElement)
      && area(result.parentElement.getBoundingClientRect()) <= 1.35 * area(result.getBoundingClientRect())) {
      result = result.parentElement;
    }
    return result;
  };

  const seeds = () => {
    const found = [];
    const counts = new Map();
    const count = (box) => {
      for (let node = box.parentElement; node && node !== document.body; node = node.parentElement) {
        counts.set(node, (counts.get(node) || 0) + 1);
      }
    };
    for (const el of document.body.querySelectorAll('*')) {
      if (isEmbed(el)) {
        found.push(el);
        continue;
      }
      if (el instanceof SVGElement) {
        if (el.localName !== 'svg' || el.closest('a, button, mjx-container') || el.parentElement.closest('svg')) continue;
        const box = el.getBoundingClientRect();
        if (box.width >= 100 && box.height >= 60 && isShown(el) && !isOutside(el) && needsPage(el)) found.push(el);
        continue;
      }
      if (el.localName === 'canvas') {
        found.push(el);
        continue;
      }
      // A box with nothing in it but its colour: a bar, or a square of a map.
      if (el.childElementCount > 2 || el.matches(`${MEDIA}, script, style, link, noscript, template, br, hr, ${CONTROLS}`)) continue;
      if (el.querySelector('*') && [...el.querySelectorAll('*')].some((child) => child.childElementCount || !child.matches('div, span, i, b'))) continue;
      if (clean(el.textContent) || !isPainted(el) || !isShown(el)) continue;
      const box = el.getBoundingClientRect();
      if (!el.closest('figure') && (box.width < 3 || box.height < 3)) continue;
      count(el);
    }
    for (const [el, boxes] of counts) {
      if (boxes >= 6 && ![...el.children].some((child) => counts.get(child) >= 6)) found.push(el);
    }
    return found;
  };

  // Small figures in a row are one figure.
  const merged = (drawings) => {
    let result = [...new Set(drawings)];
    const isBeside = (a, b) => {
      const [one, other] = [a.getBoundingClientRect(), b.getBoundingClientRect()];
      return Math.min(one.bottom, other.bottom) > Math.max(one.top, other.top)
        && (one.right <= other.left + 1 || other.right <= one.left + 1);
    };
    for (let index = 0; index < result.length; index++) {
      let parent = result[index].parentElement;
      for (let level = 0; level < 8 && isDrawing(parent); level++, parent = parent.parentElement) {
        const members = result.filter((el) => parent.contains(el));
        if (members.length < 2) continue;
        if (isBeside(members[0], members[1])) {
          result = result.filter((el) => !members.includes(el));
          result.push(parent);
          index = -1;
        }
        break;
      }
    }
    return result.filter((el) => !result.some((other) => other !== el && other.contains(el)));
  };

  // Where there is or could be a drawing: many are made only when a reader
  // gets to them.
  const places = () => {
    const found = [];
    for (const el of document.body.querySelectorAll('canvas, svg, iframe, figure, div')) {
      if (el.localName === 'iframe' && !isEmbed(el)) continue;
      if (found.some((place) => place.contains(el))) continue;
      const box = el.getBoundingClientRect();
      if (box.width < 100 || box.height < 60 || !isShown(el)) continue;
      if (el.matches('figure, div') && (el.querySelector(MEDIA) || clean(el.textContent))) {
        // A figure of parts, each of which is looked at by itself.
        if (!el.matches('figure') || !isDrawing(el)) continue;
      }
      if (!isOutside(el)) found.push(el);
    }
    return found.slice(0, 60);
  };

  // MARK: Scenes

  // The passages that scroll past `stage`, which stays in place.
  const passages = (scene, stage) => {
    const withText = (el) => [...el.children].filter((child) => !child.contains(stage) && !child.matches('script, style') && textOf(child));
    const lists = [withText(scene)];
    for (let el of lists[0]) {
      let inner = withText(el);
      while (inner.length === 1) inner = withText(inner[0]);
      lists.push(inner);
    }
    // Steps are alike; a heading above them is not.
    const alike = (list) => {
      const sizes = new Map();
      for (const el of list) {
        const key = `${el.localName}.${el.classList[0] || ''}`;
        sizes.set(key, [...(sizes.get(key) || []), el]);
      }
      return [...sizes.values()].sort((a, b) => b.length - a.length)[0] || [];
    };
    return lists.map(alike).sort((a, b) => b.length - a.length)[0];
  };

  const scenes = (drawings) => {
    const found = [];
    for (const stage of document.body.querySelectorAll('div, figure, section')) {
      if (getComputedStyle(stage).position !== 'sticky' || !isShown(stage) || isOutside(stage)) continue;
      const inside = drawings.filter((el) => stage.contains(el));
      const box = stage.getBoundingClientRect();
      if (!inside.length || box.height < 150 || found.some((scene) => scene.stage.contains(stage))) continue;
      let scene = stage.parentElement;
      for (let level = 0; level < 3 && scene && !scene.matches('body, main'); level++, scene = scene.parentElement) {
        // The stage only stays in place where there is room to scroll past.
        if (scene.getBoundingClientRect().height < box.height * 1.8) continue;
        const steps = passages(scene, stage);
        if (steps.length < 2 || steps.length > 40) continue;
        const drawing = inside.length === 1 ? inside[0] : isDrawing(stage) ? stage : inside[0];
        found.push({ stage, drawing, steps });
        break;
      }
    }
    return found;
  };

  // Games that have not begun: an empty figure among its buttons. All that
  // would be left of one is "Use the arrow keys to move".
  const games = (drawings) => {
    const found = [];
    for (const figure of document.body.querySelectorAll('figure')) {
      if (!isDrawing(figure) || textOf(figure) || drawings.some((el) => figure.contains(el) || el.contains(figure))) continue;
      if ([...figure.querySelectorAll(`${MEDIA}, svg, canvas`)].some(isShown)) continue;
      let game = figure;
      while (isDrawing(game.parentElement) && area(game.parentElement.getBoundingClientRect()) <= 1.35 * area(figure.getBoundingClientRect())) {
        game = game.parentElement;
      }
      if (game.querySelector(CONTROLS)) found.push(game);
    }
    return found;
  };

  // MARK: Showing them

  let stops = [];
  let entries = [];
  let hidden = [];
  let loading = new Set();

  const hide = (el) => {
    if (hidden.some((one) => one.el === el)) return;
    hidden.push({ el, value: el.style.getPropertyValue('visibility'), priority: el.style.getPropertyPriority('visibility') });
    el.style.setProperty('visibility', 'hidden', 'important');
  };

  const unhide = () => {
    for (const { el, value, priority } of hidden) el.style.setProperty('visibility', value, priority);
    hidden = [];
  };

  // Gives the page a frame, and ends what is animating. In a page that is
  // not on a screen no animation moves by itself, and none tells the page
  // that it has ended. Returns whether anything was.
  const advance = () => {
    document.dispatchEvent(new Event('stower-frame'));
    for (const frame of document.querySelectorAll('iframe')) {
      if (isEmbed(frame)) frame.contentWindow?.postMessage('stower-frame', '*');
    }
    let isMoving = false;
    for (const animation of document.getAnimations()) {
      const timing = animation.effect?.getComputedTiming?.();
      if (!timing || !isFinite(timing.endTime) || animation.playState === 'finished') continue;
      // Moves with the scroll position, and not with time.
      if (animation.timeline && !(animation.timeline instanceof DocumentTimeline)) continue;
      isMoving = true;
      const target = animation.effect.target;
      try { animation.finish(); } catch { continue; }
      if (!document.hidden) continue;
      animation.dispatchEvent(new AnimationPlaybackEvent('finish', {
        currentTime: animation.currentTime, timelineTime: document.timeline.currentTime,
      }));
      if (!target) continue;
      if (animation.transitionProperty) {
        target.dispatchEvent(new TransitionEvent('transitionend', { propertyName: animation.transitionProperty, bubbles: true }));
      } else if (animation.animationName) {
        target.dispatchEvent(new AnimationEvent('animationend', { animationName: animation.animationName, bubbles: true }));
      }
    }
    return isMoving;
  };

  const hideWhatCovers = (target, box) => {
    // Down to the edges, where a banner that stays in place reaches in.
    for (const across of [0.1, 0.5, 0.9]) {
      for (const down of [0.01, 0.1, 0.3, 0.5, 0.7, 0.9, 0.99]) {
        for (const el of document.elementsFromPoint(box.x + box.width * across, box.y + box.height * down)) {
          if (target.contains(el) || el.contains(target)) break;
          hide(el);
        }
      }
    }
  };

  // Around a drawing and its labels, which often stand outside its own box.
  const boxOf = (target) => {
    const parts = target.localName === 'figure' && target.querySelector('figcaption')
      ? [...target.children].filter((el) => !el.matches('figcaption') && !el.querySelector('figcaption') && area(el.getBoundingClientRect()))
      : [];
    const bounds = (boxes) => ({
      left: Math.min(...boxes.map((box) => box.left)),
      top: Math.min(...boxes.map((box) => box.top)),
      right: Math.max(...boxes.map((box) => box.right)),
      bottom: Math.max(...boxes.map((box) => box.bottom)),
    });
    const own = bounds((parts.length ? parts : [target]).map((el) => el.getBoundingClientRect()));
    const isNear = (box) => box.left > own.left - 60 && box.top > own.top - 60 && box.right < own.right + 60 && box.bottom < own.bottom + 60;
    const labels = [...target.querySelectorAll('*')]
      .filter((el) => !el.childElementCount && clean(el.textContent) && isShown(el) && !el.closest('figcaption'))
      .map((el) => el.getBoundingClientRect())
      .filter((box) => area(box) && isNear(box));
    const drawn = [...target.querySelectorAll('svg, canvas')].filter((el) => isShown(el) && !el.parentElement.closest('svg'))
      .map((el) => el.getBoundingClientRect()).filter(area);
    const all = bounds([own, ...labels]);
    const left = Math.max(0, all.left);
    return {
      x: left,
      y: all.top,
      width: Math.min(innerWidth, all.right) - left,
      height: all.bottom - all.top,
      // Some charts keep the width they were first drawn at.
      isCutOff: Math.max(all.right, ...drawn.map((box) => box.right)) > innerWidth + 4,
    };
  };

  const label = (el) => {
    if (el.localName === 'iframe') return clean(el.title || el.getAttribute('aria-label')).slice(0, 300);
    const named = el.closest('[aria-label]') === el ? el : el.querySelector('svg[aria-label], canvas[aria-label], [role=img][aria-label]');
    const text = clean(named?.getAttribute('aria-label')) || clean(el.querySelector('svg > title')?.textContent);
    return text.slice(0, 300);
  };

  globalThis.stowerFigures = {
    page: null,
    reveal,
    advance,

    look: () => {
      stops = places();
      for (const frame of stops) {
        if (frame.localName !== 'iframe' || frame.loading !== 'lazy') continue;
        loading.add(frame);
        frame.addEventListener('load', () => loading.delete(frame), { once: true });
        frame.loading = 'eager';
      }
      return stops.length;
    },

    // Whether frames that were waiting to be scrolled to are still loading.
    isLoading: () => loading.size > 0,

    // Whether any drawing is in a frame, which lays itself out in its own time.
    hasFrames: () => entries.some(({ el }) => el.localName === 'iframe'),

    visit: (index) => {
      stops[index].scrollIntoView({ block: 'center', behavior: 'instant' });
      return true;
    },

    // How many pictures each drawing needs. From here on `page` is a copy of
    // the document, which the pictures go in.
    find: () => {
      scrollTo({ top: 0, behavior: 'instant' });
      const drawings = seeds().map(drawingAround).filter(Boolean);
      const staged = scenes(drawings);
      const still = merged(drawings.filter((el) => !staged.some(({ stage }) => stage.contains(el))))
        .filter((el) => !staged.some(({ stage }) => el.contains(stage)));
      entries = [
        ...still.map((el) => ({ el, whole: el, steps: null })),
        ...staged.map(({ stage, drawing, steps }) => ({ el: drawing, whole: stage, steps })),
      ].sort((a, b) => (a.whole.compareDocumentPosition(b.whole) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
      if (!entries.length) return [];
      const mark = (apply) => entries.forEach((entry, index) => {
        apply(entry.whole, 'data-stower-drawing', `${index}`);
        entry.steps?.forEach((step, number) => apply(step, 'data-stower-step', `${index}-${number}`));
      });
      const unplayed = games(entries.map((entry) => entry.whole));
      mark((el, name, value) => el.setAttribute(name, value));
      for (const game of unplayed) game.setAttribute('data-stower-hidden', '1');
      globalThis.stowerFigures.page = document.cloneNode(true);
      mark((el, name) => el.removeAttribute(name));
      for (const game of unplayed) game.removeAttribute('data-stower-hidden');
      return entries.map((entry) => entry.steps?.length ?? 0);
    },

    // Scrolls to a drawing as a reader would.
    approach: (index, step) => {
      const { el, steps } = entries[index];
      if (!el.isConnected || (steps && !steps[step].isConnected)) return false;
      unhide();
      for (const control of el.querySelectorAll(`${CONTROLS}, figcaption`)) hide(control);
      if (steps) for (const passage of steps) hide(passage);
      const block = el.getBoundingClientRect().height > innerHeight ? 'start' : 'center';
      (steps ? steps[step] : el).scrollIntoView({ block, inline: 'nearest', behavior: 'instant' });
      return true;
    },

    // Where the drawing is, with nothing in front of it.
    uncover: (index) => {
      const { el } = entries[index];
      const box = boxOf(el);
      if (box.width < 40 || box.height < 40) return null;
      hideWhatCovers(el, box);
      return [box.x, box.y, box.width, box.height, box.isCutOff ? 1 : 0];
    },

    // Puts pictures in the copy of the page. A drawing without one is left
    // as it was.
    place: (pictures) => {
      const page = globalThis.stowerFigures.page;
      const image = (picture, source) => {
        const img = page.createElement('img');
        img.setAttribute('src', picture.address);
        img.setAttribute('width', Math.round(picture.width));
        img.setAttribute('height', Math.round(picture.height));
        img.setAttribute('alt', label(source));
        return img;
      };
      // What is in a frame is often made to be used and not only looked at.
      const source = (frame) => {
        const link = page.createElement('a');
        link.className = 'stower-embed-source';
        link.setAttribute('href', frame.src);
        link.textContent = 'Open interactive version';
        return link;
      };
      entries.forEach((entry, index) => {
        const drawing = page.querySelector(`[data-stower-drawing="${index}"]`);
        const own = pictures.filter((picture) => picture.drawing === index);
        if (!drawing || !own.length) return;
        const isFrame = entry.el.localName === 'iframe';
        const around = isFrame && own.length === 1 ? drawing.closest('figure') : null;
        if (around) {
          const caption = around.querySelector('figcaption') || around.appendChild(page.createElement('figcaption'));
          if (clean(caption.textContent)) caption.append(' ');
          caption.append(source(entry.el));
          drawing.replaceWith(image(own[0], entry.el));
          return;
        }
        const figure = page.createElement('figure');
        if (own.length === 1 && isFrame) {
          const caption = page.createElement('figcaption');
          caption.append(source(entry.el));
          figure.append(image(own[0], entry.el), caption);
          drawing.replaceWith(figure);
          return;
        }
        if (own.length === 1) {
          figure.append(image(own[0], entry.el));
          const caption = drawing.querySelector('figcaption');
          if (caption) figure.append(caption);
          drawing.replaceWith(figure);
          return;
        }
        for (const picture of own) {
          const step = page.querySelector(`[data-stower-step="${index}-${picture.step}"]`);
          if (!step) continue;
          const stepFigure = page.createElement('figure');
          stepFigure.append(image(picture, entry.el));
          step.append(stepFigure);
        }
        drawing.remove();
      });
      for (const name of ['data-stower-drawing', 'data-stower-step']) {
        for (const el of page.querySelectorAll(`[${name}]`)) el.removeAttribute(name);
      }
      globalThis.stowerFolds?.open(page);
      return page.documentElement.outerHTML;
    },
  };
})();
