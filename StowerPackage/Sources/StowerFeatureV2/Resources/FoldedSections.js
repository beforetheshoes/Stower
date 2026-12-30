// Finds the sections of an article that a page keeps folded away until
// they are pressed, and opens them in a copy of the page.
//
// `mark` runs on the page itself and only adds attributes. `open` changes the
// copy that the article is read from, where a section's control becomes a
// heading and its panel an ordinary part of the text.
globalThis.stowerFolds = (() => {
  const PANEL = 'data-stower-folded';
  // "3 Step 1" is a third-level heading. An empty one is a control that says
  // nothing about what it opens.
  const TITLE = 'data-stower-fold-title';

  // In the copy, a section that was opened and has a name.
  const OPENED = 'data-stower-opened';

  const CONTROLS = '[aria-expanded], [data-toggle=collapse], [data-bs-toggle=collapse]';
  const ARTICLE = 'h1, main, article, [role=main], [itemprop~=articleBody]';
  const PAGE = 'html, body, main, article, [role=main], [itemprop~=articleBody]';
  const FURNITURE = 'nav, footer, aside, dialog, menu, form, [role=navigation], [role=contentinfo], [role=complementary], '
    + '[role=menu], [role=menubar], [role=toolbar], [role=search], [role=dialog], [role=alertdialog], [role=listbox]';
  const POPUP = '[role=dialog], [role=alertdialog], [role=menu], [role=listbox], [role=tooltip], dialog, menu, nav';
  const POPUP_NAME = /(^|[-_\s])(dropdown|popover|popup|tooltip|modal|off-?canvas|drawer|sub-?menu|lightbox)([-_\s]|$)/i;
  const MEMBERS = '[class*=paywall i], [id*=paywall i], [class*=regwall i], [class*=subscriber i], [class*=members-only i], '
    + '[class*=member-only i], [class*=premium i]';
  const MEDIA = 'img, picture, video, audio, iframe';
  const longestLabel = 200;

  const whole = (words) => new RegExp(`^[^\\p{L}\\p{N}]*(?:${words})[^\\p{L}\\p{N}]*$`, 'iu');
  // Says what pressing it does, and not what it opens.
  const isBare = (label) => whole('(?:(?:click |tap |press )?(?:to )?(?:expand|collapse|open|close|toggle|show|hide|expanded|collapsed|closed)'
    + '(?: (?:or|and|/) (?:expand|collapse|open|close|show|hide))?(?: (?:this )?(?:section|panel|contents?|accordion|item))?|this section)?').test(label);
  // The text goes on in the panel.
  const isMore = (label) => whole('(?:continue|keep) reading(?: .*)?|(?:(?:read|show|see|view|display|load|learn|expand) )?'
    + '(?:more|less|all|everything|the rest|(?:the )?(?:full|whole|entire)(?: [\\p{L}\\p{N}]+){0,3})(?: (?:about|of|on) .*| details| info(?:rmation)?| text)?').test(label);
  // The reader is meant to think first.
  const isAnswer = (label) => whole('(?:(?:click|tap|show|see|view|reveal|check|display|get|open|hide|need|want)\\b.{0,30} )?(?:(?:the|an?|your|my|correct|right) )*'
    + '(?:answers?|solutions?|explanations?|hints?|spoilers?|reveal)(?: key)?(?: (?:to|for) .*)?(?: \\d+)?').test(label);
  // Leads away from the article, or to what others say of it.
  const isElsewhere = (label) => whole('(?:(?:sign|log)[ -]?(?:in|up|out)|subscribe|register|join|unlock|upgrade)(?: (?:here|now|today|(?:to|for) (?:continue|keep|read|unlock|access|view|see|more|free|full).*))?'
    + '|(?:for )?(?:members|subscribers)(?: only)?'
    + '|(?:(?:leave|view|show|post|add|see|read|write|hide|join)\\b.{0,12} )?(?:\\d[\\d,.]* )?(?:comments?|repl(?:y|ies)|responses?)(?: \\(?\\d[\\d,.]*\\)?)?'
    + '|share(?: (?:this|on|via)\\b.*)?|follow(?: us)?|search|(?:main |site )?menu|navigation|filters?|sort(?: by)?|(?:manage |accept )?cookies?\\b.*').test(label);

  const plain = (el) => (el.textContent || '').replace(/\s+/g, ' ').trim();
  const bare = (text) => text.replace(/\s+/g, '');
  const follows = (a, b) => !!(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);

  // Whether an element itself is why its text is not shown.
  const isShut = (el) => {
    if (el.hasAttribute('inert') || el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true') return true;
    const style = getComputedStyle(el);
    if (style.display === 'none') return true;
    const isUnseen = (value) => value === 'hidden' || value === 'collapse';
    if (isUnseen(style.visibility)) return !el.parentElement || !isUnseen(getComputedStyle(el.parentElement).visibility);
    // Slid shut.
    return style.overflowY !== 'visible' && el.clientHeight <= 1 && el.getClientRects().length > 0 && !!plain(el);
  };

  // What a control says, without its plus sign, its arrow and its "Show".
  const labelOf = (el) => {
    const parts = [];
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const node = walker.currentNode;
      const text = node.nodeValue.replace(/\s+/g, ' ');
      if (!text.trim()) {
        if (parts.length) parts.push({ text: ' ' });
        continue;
      }
      if (text.length > longestLabel * 2) return null;
      let isRead = true;
      let isInline = true;
      for (let at = node.parentElement; at && at !== el; at = at.parentElement) {
        if (at.matches('svg, style, script, noscript, template, [aria-hidden=true]')) isRead = false;
        const display = getComputedStyle(at).display;
        if (display === 'none') isRead = false;
        if (!display.startsWith('inline') && display !== 'contents') isInline = false;
      }
      if (isRead) parts.push({ text: isInline ? text : ` ${text} `, isBare: isBare(text) });
    }
    const said = parts.some((part) => part.isBare === false) ? parts.filter((part) => !part.isBare) : parts;
    return said.map((part) => part.text).join('').replace(/\s+/g, ' ').trim()
      .replace(/^[+\-–−×✕▸▾▴►▼▲⌄›»>]\s+|\s+[+\-–−×✕▸▾▴►▼▲⌄›»>]$/gu, '');
  };

  // The panel a control names, or null. `undefined` is one that names none.
  const namedPanel = (control) => {
    const ids = (control.getAttribute('aria-controls') || '').trim().split(/\s+/).filter(Boolean);
    if (ids.length > 1) return null;
    const named = ids.length ? document.getElementById(ids[0]) : null;
    if (named) return named;
    if (!control.matches('[data-toggle=collapse], [data-bs-toggle=collapse]')) return ids.length ? null : undefined;
    const target = control.getAttribute('data-bs-target') || control.getAttribute('data-target') || control.getAttribute('href') || '';
    if (!/^[#.]./.test(target)) return null;
    try {
      const found = document.querySelectorAll(target);
      return found.length === 1 ? found[0] : null;
    } catch { return null; }
  };

  // The control with the box around it that says no more than it does, or
  // the title that stands beside a control with only an icon.
  const headerOf = (control, panel) => {
    let header = control;
    let label = labelOf(header);
    while (label !== null && isBare(label)) {
      const parent = header.parentElement;
      if (!parent || parent.matches(PAGE)) return null;
      if (panel && parent.contains(panel)) {
        const title = header.previousElementSibling;
        label = title && !title.contains(panel) && title !== panel ? labelOf(title) : null;
        return label && !isBare(label) ? { header: title, control: header, label } : null;
      }
      header = parent;
      label = labelOf(header);
    }
    if (!label) return null;
    while (header.parentElement && !header.parentElement.matches(PAGE)) {
      const parent = header.parentElement;
      if (panel && parent.contains(panel) || plain(parent).length > plain(header).length + 20) break;
      if (labelOf(parent) !== label || parent.querySelectorAll(MEDIA).length > header.querySelectorAll(MEDIA).length) break;
      header = parent;
    }
    return { header, control: header, label };
  };

  // A panel and the boxes inside it that hold all of its text. Any of them
  // can be the one that is shut.
  const boxesOf = (panel) => {
    const text = plain(panel);
    const boxes = [panel];
    while (panel.parentElement && !panel.parentElement.matches(PAGE) && plain(panel.parentElement) === text) {
      panel = panel.parentElement;
      boxes.unshift(panel);
    }
    for (let at = boxes.at(-1); text;) {
      at = [...at.children].find((child) => plain(child) === text);
      if (!at) break;
      boxes.push(at);
    }
    return boxes;
  };

  const forget = () => {
    for (const name of [PANEL, TITLE]) {
      for (const el of document.querySelectorAll(`[${name}]`)) el.removeAttribute(name);
    }
  };

  const mark = () => {
    forget();
    if (!document.body) return 0;
    // What is not free is not for Stower to open.
    const isNotFree = [...document.querySelectorAll('script[type="application/ld+json"]')]
      .some((script) => /"isAccessibleForFree"\s*:\s*"?(https?:\/\/schema\.org\/)?false/i.test(script.textContent));
    if (isNotFree) return 0;

    const controls = [...document.querySelectorAll(CONTROLS)].filter((el) => el.localName !== 'summary' && !el.matches('input, select, textarea'));
    if (!controls.length) return 0;
    const named = new Map(controls.map((control) => [control, namedPanel(control)]));
    const landmarks = [...new Set([...controls, ...named.values()])].filter(Boolean);

    const kept = new Set();
    const isShown = (el) => {
      let at = el;
      let isInside = false;
      for (; at && at !== document.body; at = at.parentElement) {
        if (kept.has(at)) isInside = true;
        else if (isShut(at)) return false;
      }
      return isInside || el.getClientRects().length > 0;
    };
    const isFurniture = (el) => {
      for (let at = el; at && at !== document.body; at = at.parentElement) {
        if (at.matches(FURNITURE) && !at.querySelector(ARTICLE)) return true;
        if (at.matches('header, [role=banner]') && !at.querySelector(ARTICLE) && !at.parentElement.closest(ARTICLE)) return true;
      }
      return false;
    };
    // Choices to tick around it make it a quiz, or a form.
    const isAmongChoices = (control, panel) => {
      const choices = 'input[type=radio], input[type=checkbox]';
      if (panel.querySelector(choices)) return true;
      for (let at = control.parentElement; at && !at.matches(PAGE); at = at.parentElement) {
        if (plain(at).length - (at.contains(panel) ? plain(panel).length : 0) > 600) return false;
        if (at.querySelector(choices)) return true;
      }
      return false;
    };

    let shownText = null;
    const isRepeated = (panel) => {
      if (shownText === null) {
        const seen = new Map();
        const texts = [];
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const parent = walker.currentNode.parentElement;
          if (!seen.has(parent)) seen.set(parent, !parent.closest('script, style, noscript, template') && isShown(parent));
          if (seen.get(parent)) texts.push(bare(walker.currentNode.nodeValue));
        }
        shownText = texts.join('');
      }
      const passages = [...panel.querySelectorAll('p, li, td, dd')].filter((el) => !el.querySelector('p, li, td')).map((el) => bare(plain(el)));
      const long = passages.filter((text) => text.length >= 40);
      const compared = long.length ? long : [bare(plain(panel))].filter((text) => text.length >= 40);
      const length = (list) => list.reduce((sum, text) => sum + text.length, 0);
      return compared.length > 0 && length(compared.filter((text) => shownText.includes(text))) * 2 >= length(compared);
    };

    const isBetween = (el, first, last) => follows(first, el) && follows(el, last) && !first.contains(el) && !el.contains(last);
    const isBeside = (header, panel, label) => {
      if (header.contains(panel) || panel.contains(header)) return false;
      const isBelow = follows(header, panel);
      if (!isBelow && !isMore(label)) return false;
      const [first, last] = isBelow ? [header, panel] : [panel, header];
      const range = document.createRange();
      range.setStartAfter(first);
      range.setEndBefore(last);
      if (range.toString().trim().length > 200) return false;
      return !landmarks.some((el) => isBetween(el, first, last));
    };

    const isMostlyLinks = (panel) => {
      const linked = [...panel.querySelectorAll('a[href]')].reduce((sum, link) => sum + plain(link).length, 0);
      return linked > plain(panel).length * 0.6;
    };
    const saysNothing = (panel) => {
      if (panel.querySelector(MEDIA)) return false;
      const copy = panel.cloneNode(true);
      for (const el of copy.querySelectorAll('form, button, input, select, textarea, label, script, style, noscript, template')) el.remove();
      return !plain(copy);
    };
    const isPopup = (box) => box.matches(POPUP) || POPUP_NAME.test(box.getAttribute('class') || '')
      || ['fixed', 'absolute'].includes(getComputedStyle(box).position);

    const folds = [];
    // The way from one element up to what it shares with the other. Items of
    // one accordion are built alike.
    const isAlike = (a, b) => {
      let common = a;
      while (common && !common.contains(b)) common = common.parentElement;
      const path = (el) => {
        const names = [];
        for (let at = el; at && at !== common; at = at.parentElement) names.push(at.localName);
        return names.join('>');
      };
      return !!common && a !== b && !common.matches('html, body') && path(a) === path(b);
    };

    const consider = (control) => {
      if (folds.some((fold) => fold.control === control) || control.getAttribute('aria-expanded') === 'true') return false;
      if (!['false', null].includes(control.getAttribute('aria-haspopup'))) return false;
      let panel = named.get(control);
      if (panel === null || !isShown(control) || isFurniture(control)) return false;
      const title = headerOf(control, panel);
      if (!title || title.label.length > longestLabel) return false;
      const { header, label } = title;
      if (panel === undefined) {
        panel = header.nextElementSibling;
        if (!panel || panel.matches(CONTROLS) || panel.querySelector(CONTROLS) && !plain(panel)) return false;
      }
      if (isAnswer(label) || isElsewhere(label)) return false;
      // A note in the text, or a page number.
      if (!/\p{L}|\d{4}/u.test(label) || !isMore(label) && control.closest('p, sup')) return false;

      const boxes = boxesOf(panel);
      if (boxes.some((box) => kept.has(box)) || !boxes.some(isShut) || boxes.some(isPopup)) return false;
      if (boxes[0].matches(MEMBERS) || boxes[0].querySelector(MEMBERS) || boxes[0].parentElement.matches(`${MEMBERS}`) && !boxes[0].parentElement.matches(PAGE)) return false;
      if (!isBeside(header, boxes[0], label) || !isShown(boxes[0].parentElement)) return false;
      if (saysNothing(boxes[0]) || isAmongChoices(control, boxes[0]) || isRepeated(boxes[0])) return false;
      if (isMostlyLinks(boxes[0]) && !folds.some((fold) => isAlike(fold.control, control))) return false;

      folds.push({ control, header, boxes, label: isMore(label) ? '' : label, spare: title.control });
      for (const box of boxes) kept.add(box);
      shownText += bare(plain(boxes[0]));
      return true;
    };
    // Again for the ones inside those that were found, and beside them.
    for (let pass = 0; pass < 4; pass += 1) {
      if (!controls.map(consider).some(Boolean)) break;
    }

    const levelOf = (header) => {
      const heading = header.closest('h1, h2, h3, h4, h5, h6') || header.querySelector('h1, h2, h3, h4, h5, h6');
      return heading ? Math.max(2, Number(heading.localName[1])) : 3;
    };
    const name = (header, spare, label) => {
      if (spare !== header) spare.setAttribute(TITLE, '');
      header.setAttribute(TITLE, label ? `${levelOf(header)} ${label}` : '');
    };
    const titled = folds.filter((fold) => fold.label);
    for (const { header, spare, boxes, label } of folds) {
      name(header, spare, label);
      // Several with names are a list of questions or steps. A single one
      // can be the rest of an article that is held back.
      const kind = !label ? 'rest' : titled.length > 1 ? 'section' : 'only';
      for (const box of boxes) box.setAttribute(PANEL, kind);
    }
    // One of them may be open already, and is told apart the same way.
    for (const control of controls) {
      if (control.getAttribute('aria-expanded') !== 'true' || !isShown(control)) continue;
      if (!titled.some((fold) => isAlike(fold.control, control))) continue;
      const title = headerOf(control, named.get(control));
      if (title && title.label.length <= longestLabel && !title.header.hasAttribute(TITLE)) name(title.header, title.control, title.label);
    }
    return folds.length;
  };

  // Opens what `mark` found in `page`, a copy of the document.
  const open = (page) => {
    const marked = page.querySelectorAll(`[${PANEL}], [${TITLE}]`);
    for (const el of marked) {
      for (let at = el.parentElement; at; at = at.parentElement) {
        if (at.matches('[role=tablist], [role=tab]')) at.removeAttribute('role');
      }
    }
    // A list of nothing else is there for its looks.
    for (const list of new Set([...page.querySelectorAll(`li [${TITLE}]`)].map((el) => el.closest('li').parentElement))) {
      if (!list?.matches('ul, ol') || ![...list.children].every((item) => item.querySelector(`[${TITLE}]`))) continue;
      for (const el of [...list.children, list]) {
        const box = page.createElement('div');
        box.append(...el.childNodes);
        el.replaceWith(box);
      }
    }
    for (const el of page.querySelectorAll(`[${PANEL}]`)) {
      if (el.getAttribute(PANEL) !== 'rest' && !el.parentElement.closest(`[${OPENED}]`)) el.setAttribute(OPENED, '');
      for (const attribute of [PANEL, 'hidden', 'aria-hidden', 'inert', 'x-cloak', 'style', 'class', 'role']) el.removeAttribute(attribute);
    }
    for (const el of page.querySelectorAll(`[${TITLE}]`)) {
      const [, level, label] = /^(\d) (.*)$/.exec(el.getAttribute(TITLE)) || [];
      if (!label) {
        el.remove();
      } else if (el.matches('dt, td, th')) {
        el.removeAttribute(TITLE);
        el.textContent = label;
      } else {
        const title = page.createElement(el.closest('dt, td, th, li') ? 'p' : `h${level}`);
        title.textContent = label;
        el.replaceWith(title);
      }
    }
    return page;
  };

  return { mark, forget, open };
})();
