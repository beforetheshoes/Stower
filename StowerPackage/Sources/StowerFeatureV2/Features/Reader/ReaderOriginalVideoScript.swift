/// Puts a link where an original page has a player that cannot play.
///
/// Videos are not part of a saved page, and nothing on it may reach the
/// network, so a player would stay black, or wait for its video for ever.
/// Call the function it returns with whether the page's own scripts run.
enum ReaderOriginalVideoScript {
    static let runtime = """
        (function(scriptsRun) {
            if (window.__stowerVideosInstalled) { return; }
            window.__stowerVideosInstalled = true;

            var videoHosts = /(^|\\.)(youtube(-nocookie)?\\.com|youtu\\.be|vimeo\\.com|dailymotion\\.com|twitch\\.tv|wistia\\.(com|net)|brightcove\\.net|jwplayer\\.com|jwplatform\\.com|streamable\\.com|loom\\.com|ted\\.com|bilibili\\.com)$/;
            var pageAddress = document.baseURI.split('#')[0];

            function webAddress(text) {
                try {
                    var address = new URL(text, document.baseURI);
                    return /^https?:$/.test(address.protocol) ? address : null;
                } catch (error) { return null; }
            }

            // The page a person would watch the video on.
            function watchAddress(address) {
                var id;
                if (/(^|\\.)youtube(-nocookie)?\\.com$/.test(address.hostname)) {
                    id = address.pathname.match(/^\\/embed\\/([\\w-]+)/);
                    if (id && id[1] !== 'videoseries') { return 'https://www.youtube.com/watch?v=' + id[1]; }
                }
                if (address.hostname === 'player.vimeo.com') {
                    id = address.pathname.match(/^\\/video\\/(\\d+)/);
                    if (id) { return 'https://vimeo.com/' + id[1]; }
                }
                return address.href;
            }

            // Too small to be watched: a counter, or a player put aside.
            function isSeen(element) {
                var box = element.getBoundingClientRect();
                return box.width >= 120 && box.height >= 60 && getComputedStyle(element).visibility !== 'hidden';
            }

            function fixedPart(element) {
                var fixed = null;
                for (; element && element !== document.body; element = element.parentElement) {
                    if (getComputedStyle(element).position === 'fixed') { fixed = element; }
                }
                return fixed;
            }

            function putAway(element) { element.style.setProperty('display', 'none', 'important'); }

            function standIn(element, words) {
                var box = element.getBoundingClientRect();
                var style = getComputedStyle(element);
                var host = document.createElement('div');
                host.setAttribute('data-stower-video', '');
                var place = ['all:initial', 'display:block', 'box-sizing:border-box', 'min-height:60px'];
                if (style.position === 'absolute') {
                    var around = element.offsetParent || document.body;
                    var fills = Math.abs(around.clientWidth - box.width) < 3 && Math.abs(around.clientHeight - box.height) < 3;
                    place.push('position:absolute', fills
                        ? 'inset:0'
                        : 'left:' + element.offsetLeft + 'px;top:' + element.offsetTop + 'px;width:' + box.width + 'px;height:' + box.height + 'px');
                } else {
                    place.push('position:relative', 'width:' + box.width + 'px', 'max-width:100%', 'height:' + box.height + 'px',
                        'margin:' + style.margin, 'float:' + style.cssFloat);
                }
                host.style.cssText = place.join(';');

                var root = host.attachShadow({ mode: 'open' });
                var look = document.createElement('style');
                look.textContent = 'a { position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center;'
                    + ' justify-content: center; gap: 6px; padding: 8px; box-sizing: border-box; overflow: hidden; text-align: center;'
                    + ' text-decoration: none; background: #1c1c1e; color: #fff; font: 15px/1.3 -apple-system, sans-serif; }'
                    + ' img { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; opacity: 0.35; }'
                    + ' span { position: relative; } .title { font-weight: 600; } .open { color: #6cb2ff; font-weight: 600; }';
                var link = document.createElement('a');
                link.href = words.address;
                if (words.poster) {
                    var poster = document.createElement('img');
                    poster.alt = '';
                    poster.onerror = function() { poster.remove(); };
                    poster.src = words.poster;
                    link.append(poster);
                }
                [['title', words.title], ['', words.explanation], ['open', 'Open in Browser']].forEach(function(line) {
                    if (!line[1]) { return; }
                    var span = document.createElement('span');
                    span.className = line[0];
                    span.textContent = line[1];
                    link.append(span);
                });
                root.append(look, link);
                element.before(host);
                putAway(element);
            }

            function replaceFrame(frame) {
                var address = webAddress(frame.getAttribute('src') || '') || webAddress(frame.getAttribute('data-src') || '');
                if (!address || !isSeen(frame)) { return; }
                var isVideo = videoHosts.test(address.hostname);
                if (!isVideo && !/autoplay|picture-in-picture/.test(frame.getAttribute('allow') || '')) { return; }
                var fixed = fixedPart(frame);
                if (fixed) { putAway(fixed); return; }
                standIn(frame, {
                    address: watchAddress(address),
                    title: frame.title,
                    explanation: isVideo ? 'This video isn’t in the saved copy.' : 'This player isn’t in the saved copy.'
                });
            }

            // How much text lies over a box, and how much beside it. The
            // menus of a player are not text, nor is what it keeps hidden,
            // or says to screen readers only.
            function textAround(part, box) {
                var over = 0, beside = 0;
                var texts = document.createTreeWalker(part, NodeFilter.SHOW_TEXT);
                while (texts.nextNode()) {
                    var length = texts.currentNode.data.trim().length;
                    var holder = texts.currentNode.parentElement;
                    if (!length || holder.closest('button, [role=button], [role=menu]')
                        || !holder.checkVisibility({ opacityProperty: true, visibilityProperty: true })
                        || (holder.clientWidth === 1 && holder.clientHeight === 1)) { continue; }
                    var range = document.createRange();
                    range.selectNodeContents(texts.currentNode);
                    var lines = range.getBoundingClientRect();
                    if (!lines.width || !lines.height) { continue; }
                    var x = lines.left + lines.width / 2, y = lines.top + lines.height / 2;
                    if (x >= box.left && x <= box.right && y >= box.top && y <= box.bottom) { over += length; } else { beside += length; }
                }
                return { over: over, beside: beside };
            }

            function replaceVideo(video) {
                if (!isSeen(video)) { return; }
                var fixed = fixedPart(video);
                if (fixed) { putAway(fixed); return; }
                // The player is all that shares the video's place: its
                // buttons, its spinner. With a lot of text over it, the
                // video is a background, and the text is the page's.
                var box = video.getBoundingClientRect();
                var player = video;
                for (var part = video.parentElement; part && part !== document.body; part = part.parentElement) {
                    var size = part.getBoundingClientRect();
                    if (size.height > box.height * 1.25 || size.width > box.width * 1.25) { break; }
                    var text = textAround(part, box);
                    if (text.over > 60) { return; }
                    if (text.beside) { break; }
                    player = part;
                }
                standIn(player, {
                    address: pageAddress,
                    title: video.title || video.getAttribute('aria-label'),
                    poster: video.poster,
                    explanation: 'This video isn’t in the saved copy.'
                });
            }

            function check(video) {
                var sources = [video.getAttribute('src')].concat(Array.from(video.querySelectorAll('source')).map(function(source) {
                    return source.getAttribute('src');
                })).filter(function(source) { return source && !source.startsWith('blob:'); });
                if (!sources.length) {
                    if (!scriptsRun) { replaceVideo(video); }
                } else if (video.error || video.networkState === HTMLMediaElement.NETWORK_NO_SOURCE) {
                    replaceVideo(video);
                } else if (video.preload === 'none' && video.readyState === 0) {
                    // It would find out only once it is played.
                    video.preload = 'metadata';
                    video.load();
                }
            }

            document.addEventListener('error', function(event) {
                var video = event.target.closest && event.target.closest('video');
                // A video tries its next source once this one has failed.
                if (video) { setTimeout(function() { check(video); }, 50); }
            }, true);
            document.querySelectorAll('iframe').forEach(replaceFrame);
            document.querySelectorAll('video').forEach(check);
        })
        """
}
