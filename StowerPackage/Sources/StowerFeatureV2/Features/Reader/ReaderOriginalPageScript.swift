/// The script Stower adds to an original page. It runs whether or not the
/// page's own scripts do.
enum ReaderOriginalPageScript {
    static let runtime = """
        (function() {
            if (window.stowerShowSection) { return; }

            // Scripts are off, so WebKit shows what the page keeps for people
            // without them. It was not on the page that was saved.
            var style = document.createElement('style');
            style.textContent = 'noscript { display: none !important; }';
            (document.head || document.documentElement).appendChild(style);

            function comparable(text) {
                return (text || '').normalize('NFKC').toLowerCase()
                    .replace(/[^\\p{L}\\p{N}]+/gu, ' ').trim();
            }

            function isShown(element) { return element.getClientRects().length > 0; }

            function wait(milliseconds) {
                return new Promise(function(done) { setTimeout(done, milliseconds); });
            }

            // Pairs titles with headings that say the same, keeping both in
            // order: the longest common subsequence. That tells apart
            // headings with the same text, and passes over those only one
            // side has.
            function pair(titles, headings) {
                var lengths = [];
                for (var i = titles.length; i >= 0; i--) {
                    lengths[i] = new Array(headings.length + 1).fill(0);
                    if (i === titles.length) { continue; }
                    for (var j = headings.length - 1; j >= 0; j--) {
                        lengths[i][j] = titles[i] && titles[i] === headings[j].text
                            ? lengths[i + 1][j + 1] + 1
                            : Math.max(lengths[i + 1][j], lengths[i][j + 1]);
                    }
                }
                var found = new Array(titles.length).fill(null);
                var t = 0, h = 0;
                while (t < titles.length && h < headings.length) {
                    if (titles[t] && titles[t] === headings[h].text
                        && lengths[t][h] === lengths[t + 1][h + 1] + 1) {
                        found[t++] = headings[h++].element;
                    } else if (lengths[t + 1][h] >= lengths[t][h + 1]) {
                        t++;
                    } else {
                        h++;
                    }
                }
                return { found: found, count: lengths[0][0] };
            }

            // The menu, the sidebar and the footer have headings too. The
            // article is the smallest part of the page with the most of the
            // titles in it.
            function sections(titles) {
                var all = Array.from(document.querySelectorAll('h1,h2,h3,h4,h5,h6,[role=heading]'))
                    .map(function(element) { return { element: element, text: comparable(element.textContent) }; })
                    .filter(function(heading) { return heading.text && isShown(heading.element); });
                var best = null;
                [document.body].concat(Array.from(
                    document.querySelectorAll('main, [role=main], article, [itemprop~=articleBody]')
                )).forEach(function(part) {
                    var headings = all.filter(function(heading) { return part.contains(heading.element); });
                    var paired = pair(titles, headings);
                    if (!best || paired.count > best.count
                        || (paired.count === best.count && headings.length < best.size)) {
                        best = { found: paired.found, count: paired.count, size: headings.length, part: part };
                    }
                });
                return best;
            }

            function follows(a, b) {
                return !!(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING);
            }

            // Some pages set a section's title as ordinary text in bold.
            function plainTitle(text, before, after, part) {
                return Array.from(part.querySelectorAll('p, div, strong, b, summary, dt, legend, caption'))
                    .find(function(element) {
                        return element.textContent.length < text.length * 2 + 40
                            && comparable(element.textContent) === text
                            && isShown(element)
                            && (!before || follows(before, element))
                            && (!after || follows(element, after));
                    }) || null;
            }

            function section(titles, position) {
                var texts = titles.map(comparable);
                var match = sections(texts);
                var found = match.found;
                if (found[position]) { return found[position]; }
                var before = found.slice(0, position).filter(Boolean).pop() || null;
                var after = found.slice(position + 1).filter(Boolean)[0] || null;
                // Not on the page: the nearest section before it.
                return (texts[position] && plainTitle(texts[position], before, after, match.part)) || before;
            }

            // How far down the screen the page's own fixed bars reach.
            function coveredHeight(target) {
                var covered = 0;
                [0.1, 0.5, 0.9].forEach(function(share) {
                    var x = window.innerWidth * share;
                    for (var y = 1; y < window.innerHeight * 0.4; y += 8) {
                        var element = document.elementFromPoint(x, y);
                        while (element && element !== document.body) {
                            var place = getComputedStyle(element).position;
                            if ((place === 'fixed' || place === 'sticky')
                                && !element.contains(target) && !target.contains(element)) {
                                var box = element.getBoundingClientRect();
                                if (box.top <= y && box.bottom < window.innerHeight * 0.4) {
                                    covered = Math.max(covered, box.bottom);
                                }
                                break;
                            }
                            element = element.parentElement;
                        }
                    }
                });
                return covered;
            }

            function scroller(element) {
                for (var parent = element.parentElement; parent && parent !== document.body; parent = parent.parentElement) {
                    var overflow = getComputedStyle(parent).overflowY;
                    if ((overflow === 'auto' || overflow === 'scroll') && parent.scrollHeight > parent.clientHeight) {
                        return parent;
                    }
                }
                return window;
            }

            var latest = 0;

            async function show(target) {
                var request = ++latest;
                for (var parent = target; parent; parent = parent.parentElement) {
                    if (parent.tagName === 'DETAILS') { parent.open = true; }
                }
                target.scrollIntoView({ behavior: 'instant', block: 'start' });
                // Pictures reached on the way change the height of what is
                // above, and a bar may slide in once the page has moved.
                for (var pass = 0; pass < 4; pass++) {
                    var away = target.getBoundingClientRect().top - coveredHeight(target) - 12;
                    if (Math.abs(away) > 2) {
                        scroller(target).scrollBy({ top: away, behavior: 'instant' });
                    }
                    await wait(80);
                    if (request !== latest) { return; }
                }
            }

            window.stowerShowSection = async function(titles, position) {
                var target = section(titles, position);
                if (target) { await show(target); }
                return !!target;
            };

            window.stowerShowElement = show;

            // The outermost part of the page around an element that stays put
            // while the page scrolls.
            function fixedPart(element) {
                var fixed = null;
                while (element && element !== document.body && element !== document.documentElement) {
                    if (getComputedStyle(element).position === 'fixed') { fixed = element; }
                    element = element.parentElement || (element.getRootNode().host || null);
                }
                return fixed;
            }

            function putAway(element) { element.style.setProperty('display', 'none', 'important'); }

            // An ad's place at the edge of the screen, with no more in it
            // than a frame of another site and a button to close it.
            function isEmptyBar(bar) {
                if (bar.getBoundingClientRect().height > window.innerHeight * 0.4
                    || getComputedStyle(bar).backgroundImage !== 'none'
                    || comparable(bar.innerText)) { return false; }
                return !Array.from(bar.querySelectorAll('*')).some(function(element) {
                    if (element.shadowRoot || element.matches('video, canvas, input, textarea, select')) { return true; }
                    if (element.matches('img')) { return element.naturalWidth > 1; }
                    if (element.matches('svg')) { return element.getBoundingClientRect().width > 40; }
                    if (!element.matches('iframe')) { return getComputedStyle(element).backgroundImage !== 'none'; }
                    var framed = element.contentDocument && element.contentDocument.body;
                    return !!framed && !!(comparable(framed.innerText) || framed.querySelector('img, video, canvas'));
                });
            }

            [2, window.innerHeight - 2].forEach(function(y) {
                [0.1, 0.5, 0.9].forEach(function(share) {
                    var bar = fixedPart(document.elementFromPoint(window.innerWidth * share, y));
                    if (bar && isEmptyBar(bar)) { putAway(bar); }
                });
            });

            // The page's scripts are what closes a bar that lies over it.
            document.addEventListener('click', function(event) {
                var control = event.composedPath().find(function(element) {
                    return element.matches && element.matches('button, a, [role=button], [class*=close]');
                });
                if (!control || event.defaultPrevented) { return; }
                if (control.matches('a[href]:not([href^="#"])')) { return; }
                var name = [control.getAttribute('aria-label'), control.title, control.id, control.getAttribute('class')];
                var closes = /^[×✕✖✗]$/.test(control.textContent.trim())
                    || /(^|[^a-z])(close|dismiss)/i.test(name.join(' '));
                var bar = closes && fixedPart(control);
                if (!bar) { return; }
                event.preventDefault();
                putAway(bar);
            });
        })();
        """

    /// Returns whether the first screen has neither a sentence nor a picture.
    /// The label and the frame of an ad are neither.
    static let looksBlank = """
        const width = window.innerWidth || 390;
        const height = window.innerHeight || 800;
        const isOnScreen = (box) => box.bottom > 0 && box.top < height && box.right > 0 && box.left < width;
        const isShown = (element) => element.checkVisibility({ opacityProperty: true, visibilityProperty: true });
        for (const element of document.querySelectorAll('img, svg, canvas, video, iframe, object, model-viewer')) {
          const box = element.getBoundingClientRect();
          if (box.width < 100 || box.height < 100 || !isOnScreen(box) || !isShown(element)) continue;
          if (element.localName === 'img' && !element.naturalWidth) continue;
          if (/\\bad(vert\\w*)?\\b/i.test(`${element.title} ${element.ariaLabel || ''}`)) continue;
          return false;
        }
        let letters = 0;
        const texts = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        while (texts.nextNode()) {
          const text = texts.currentNode.data.trim();
          if (!text || !isShown(texts.currentNode.parentElement)) continue;
          const range = document.createRange();
          range.selectNodeContents(texts.currentNode);
          if (![...range.getClientRects()].some(isOnScreen)) continue;
          letters += text.length;
          if (letters >= 40) return false;
        }
        return true;
        """

    /// Follows links to a place on the page. As links they would open the
    /// page's address in the browser.
    static let placeLinks = """
        (function() {
            if (window.__stowerPlaceLinksInstalled) { return; }
            window.__stowerPlaceLinksInstalled = true;

            document.addEventListener('click', function(event) {
                var link = event.target && event.target.closest ? event.target.closest('a[href*="#"]') : null;
                if (!link || event.defaultPrevented) { return; }
                if (link.href.split('#')[0] !== document.baseURI.split('#')[0]) { return; }
                event.preventDefault();
                var name = link.hash.slice(1);
                try { name = decodeURIComponent(name); } catch (error) {}
                if (!name) { return; }
                var target = document.getElementById(name) || document.getElementsByName(name)[0];
                if (target) {
                    window.stowerShowElement(target);
                } else if (name === 'top') {
                    window.scrollTo({ top: 0, behavior: 'instant' });
                }
            });
        })();
        """
}
