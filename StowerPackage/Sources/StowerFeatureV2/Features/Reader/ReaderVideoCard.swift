import Foundation
import StowerData
import WebKit

/// A YouTube video inside an article: its picture and a play button, which
/// a tap replaces with YouTube's own player.
///
/// Until then the page asks YouTube for nothing. The picture is Stower's own
/// copy (see `ReaderVideoPoster`). Under it stays a link to the video, for
/// when the player cannot be used: offline, or when the owner of the video
/// lets it play only on YouTube.
enum ReaderVideoCard {
    /// Who the page says it is when a player asks.
    ///
    /// YouTube's player refuses to play (error 153) on a page that sends no
    /// referrer, and its rules for apps say what to send: an address made of
    /// the bundle identifier. A page sends its own address, so one with a
    /// player on it is loaded at this one.
    static let pageURL = pageURL(bundleIdentifier: Bundle.main.bundleIdentifier)

    static func pageURL(bundleIdentifier: String?) -> URL {
        let host = (bundleIdentifier ?? "com.ryanleewilliams.stower").lowercased()
        return URL(string: "https://\(host)/") ?? URL(string: "https://com.ryanleewilliams.stower/")!
    }

    static let playerOrigin = "https://www.youtube-nocookie.com"

    /// Whether a page has a card on it, and so belongs at `pageURL`.
    static func isPresent(in html: String) -> Bool {
        html.contains("data-yt-id=\"")
    }

    // MARK: - Markup

    /// - Parameters:
    ///   - attributes: What identifies the block, such as its index.
    ///   - address: Where the video was linked or embedded from.
    static func html(for match: YouTubeURLDetector.Match, at address: URL, title: String?, attributes: String) -> String {
        let start = YouTubeURLDetector.startSeconds(in: address)
        let isTall = match.form == .shortsVertical
        let label = title.map { "Play video: \($0)" } ?? "Play video"
        var link = YouTubeURLDetector.canonicalWatchURL(forID: match.videoID).absoluteString
        if let start {
            link += "&t=\(start)s"
        }
        return """
            <figure class="stower-yt\(isTall ? " stower-yt-shorts" : "")" \(attributes)><div class="stower-yt-wrap">\
            <button type="button" class="stower-yt-facade" data-yt-id="\(match.videoID)" data-yt-start="\(start ?? 0)" \
            aria-label="\(escaped(label))">\
            <img class="stower-yt-poster" src="\(ReaderVideoPoster.address(for: match.videoID))" alt="" loading="lazy">\
            <span class="stower-yt-play" aria-hidden="true"></span></button></div>\
            <figcaption class="stower-yt-link"><a href="\(escaped(link))" target="_blank" rel="noopener">\
            Watch on YouTube</a></figcaption></figure>
            """
    }

    /// Turns the links a captured page has in place of its YouTube players
    /// into cards. Done as the page is opened, so it holds for articles that
    /// were saved before there were cards.
    static func replacingLinks(in html: String) -> String {
        let launcher = /<p\b(?<attributes>[^>]*\bstower-embed-launcher\b[^>]*)>\s*<a\b[^>]*?\bhref="(?<address>[^"]*)"[^>]*>[^<]*<\/a>\s*<\/p>/
        var hasCard = false
        var page = html.replacing(launcher) { link in
            let address = String(link.address).replacing("&amp;", with: "&")
            guard let url = URL(string: address), let match = YouTubeURLDetector.match(url) else {
                return String(link.output.0)
            }
            hasCard = true
            let index = link.attributes.firstMatch(of: /\bdata-block-index="\d+"/).map { String($0.output) }
            return Self.html(for: match, at: url, title: nil, attributes: index ?? "")
        }
        guard hasCard else { return html }
        // The page was saved with a policy that allows no frames at all.
        if let policy = page.firstRange(of: "frame-src 'none'") {
            page.replaceSubrange(policy, with: "frame-src \(playerOrigin)")
        }
        if let head = page.firstRange(of: "</head>") {
            page.insert(contentsOf: "<style id=\"stower-video-css\">\(css)</style>", at: head.lowerBound)
        }
        return page
    }

    private static func escaped(_ text: String) -> String {
        ReaderDocumentHTMLBuilder.attrEscape(text)
    }

    // MARK: - Style

    static let css = """
        .stower-yt { margin: 28px 0; }
        .stower-yt-wrap {
          position: relative;
          width: 100%;
          aspect-ratio: 16 / 9;
          border-radius: 12px;
          overflow: hidden;
          background: #000;
        }
        .stower-yt-shorts .stower-yt-wrap {
          aspect-ratio: 9 / 16;
          max-width: 420px;
          margin: 0 auto;
        }
        .stower-yt-wrap iframe,
        .stower-yt-wrap .stower-yt-facade {
          position: absolute;
          inset: 0;
          width: 100%;
          height: 100%;
          border: 0;
        }
        .stower-yt-facade {
          padding: 0;
          margin: 0;
          background: transparent;
          cursor: pointer;
          display: block;
        }
        .stower-yt-poster {
          width: 100% !important;
          height: 100% !important;
          object-fit: cover;
          display: block;
          margin: 0 !important;
          border-radius: 0 !important;
        }
        .stower-yt-play {
          position: absolute;
          top: 50%;
          left: 50%;
          width: 60px;
          height: 60px;
          transform: translate(-50%, -50%);
          border-radius: 50%;
          background: #ff0000;
          box-shadow: 0 4px 20px rgba(0, 0, 0, 0.35);
          pointer-events: none;
        }
        .stower-yt-play::after {
          content: "";
          position: absolute;
          top: 50%;
          left: 56%;
          transform: translate(-50%, -50%);
          border-style: solid;
          border-width: 11px 0 11px 18px;
          border-color: transparent transparent transparent #fff;
        }
        .stower-yt-link { opacity: 1 !important; }
        """

    // MARK: - Script

    /// Where the page goes to ask the app to start the player. Refused by
    /// `ReaderNavigationDecider`, which calls `play(on:)` instead.
    static let playHost = "play-video"

    /// Starts the player that was last put on the page.
    ///
    /// WebKit lets a video with sound start only from a tap, and by the time
    /// the player has loaded, the tap that asked for it is over: it would
    /// wait for a second one. What the app itself runs counts as a tap.
    @MainActor
    static func play(on page: WebPage) async {
        _ = try? await page.callJavaScript("if (window.stowerPlayVideo) { window.stowerPlayVideo(); }")
    }

    /// Plays a card's video where it is when it is tapped. Safe to run twice.
    static let script = """
        (function() {
            if (window.__stowerVideoCardsInstalled) { return; }
            window.__stowerVideoCardsInstalled = true;

            // A picture that could not be had leaves the plain dark card.
            document.querySelectorAll('.stower-yt-poster').forEach(function(poster) {
                poster.addEventListener('error', function() { poster.remove(); });
                if (poster.complete && poster.currentSrc && poster.naturalWidth === 0) { poster.remove(); }
            });

            var origin = '\(playerOrigin)';
            var starting = null;

            function tell(player, message) {
                if (player.contentWindow) { player.contentWindow.postMessage(JSON.stringify(message), origin); }
            }

            window.stowerPlayVideo = function() {
                if (starting) { tell(starting, { event: 'command', func: 'playVideo', args: [] }); }
            };

            // The player says when it is ready, and when it is loading (3) or
            // playing (1). Asked again until then: another message of the
            // page's to the app can take the place of this one.
            window.addEventListener('message', function(e) {
                if (!starting || e.origin !== origin || e.source !== starting.contentWindow) { return; }
                var message;
                try { message = JSON.parse(e.data); } catch (_) { return; }
                var started = message.event === 'onStateChange' && (message.info === 1 || message.info === 3);
                if (started || message.event === 'onError') {
                    starting = null;
                } else if (message.event === 'onReady') {
                    var player = starting;
                    (function ask(left) {
                        if (starting !== player || left === 0) { return; }
                        window.location.href = 'stower-reader://\(playHost)';
                        setTimeout(ask, 800, left - 1);
                    })(3);
                }
            });

            document.addEventListener('click', function(e) {
                var button = e.target.closest && e.target.closest('.stower-yt-facade');
                if (!button) { return; }
                e.preventDefault();
                var id = button.getAttribute('data-yt-id') || '';
                if (!/^[A-Za-z0-9_-]{11}$/.test(id)) { return; }

                var figure = button.closest('.stower-yt');
                var note = figure && figure.querySelector('.stower-yt-note');
                if (note) { note.remove(); }
                if (navigator.onLine === false) {
                    var caption = figure && figure.querySelector('figcaption');
                    if (!caption) { return; }
                    note = document.createElement('div');
                    note.className = 'stower-yt-note';
                    note.setAttribute('role', 'status');
                    note.textContent = 'You’re offline. This video plays when you’re back online.';
                    caption.prepend(note);
                    return;
                }

                var start = parseInt(button.getAttribute('data-yt-start'), 10) || 0;
                var player = document.createElement('iframe');
                player.title = 'YouTube video player';
                player.allow = 'autoplay; encrypted-media; picture-in-picture; fullscreen';
                player.allowFullscreen = true;
                player.referrerPolicy = 'strict-origin-when-cross-origin';
                // No autoplay: with sound on it is refused, so the app starts the
                // player instead.
                player.src = origin + '/embed/' + id + '?playsinline=1&rel=0&enablejsapi=1'
                    + '&origin=' + encodeURIComponent(window.location.origin)
                    + (start > 0 ? '&start=' + start : '');
                player.addEventListener('load', function() {
                    tell(player, { event: 'listening' });
                    tell(player, { event: 'command', func: 'addEventListener', args: ['onStateChange'] });
                });
                starting = player;
                button.replaceWith(player);
            });
        })();
        """
}
