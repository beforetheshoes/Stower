import Foundation
import WebKit

/// The page an enlarged image is on. A web view shows every kind of image an
/// article can have, drawings among them, and stays sharp when zoomed.
enum ReaderImagePage {
    private static let closeHost = "close-image"
    private static let drawnHost = "image-drawn"
    /// An image at least this wide is not fetched again at its full size.
    private static let detailedWidth = 2000

    /// - Parameter onDrawn: Called once the image is on the page.
    @MainActor
    static func make(
        for image: ReaderImage,
        onDrawn: @escaping @MainActor () -> Void = {},
        onSwipeDown: @escaping @MainActor () -> Void
    ) -> WebPage {
        var configuration = WebPage.Configuration()
        if case let .file(address, saved?) = image.picture,
           let url = URL(string: address), let scheme = URLScheme(ReaderCaptureArchive.scheme) {
            let handler = ReaderCaptureSchemeHandler()
            handler.serve([url.path: saved])
            configuration.urlSchemeHandlers[scheme] = handler
        }
        return WebPage(configuration: configuration, navigationDecider: Decider(onDrawn: onDrawn, onSwipeDown: onSwipeDown))
    }

    private struct Decider: WebPage.NavigationDeciding {
        var onDrawn: @MainActor () -> Void
        var onSwipeDown: @MainActor () -> Void

        @MainActor
        mutating func decidePolicy(
            for action: WebPage.NavigationAction,
            preferences: inout WebPage.NavigationPreferences
        ) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if url.scheme == "stower-reader" {
                switch url.host() {
                case closeHost:
                    onSwipeDown()
                case drawnHost:
                    onDrawn()
                default:
                    break
                }
            }
            return url.scheme == "about" ? .allow : .cancel
        }
    }

    static func html(for image: ReaderImage, appearance: ReaderAppearanceSettings) -> String {
        let content = switch image.picture {
        case let .file(address, _):
            "<img id=\"image\" src=\"\(escaped(address))\" alt=\"\(escaped(image.label))\" data-full-size=\"\(escaped(image.fullSizeAddress ?? ""))\">"
        case let .drawing(markup):
            "<div id=\"image\" role=\"img\" aria-label=\"\(escaped(image.label))\">\(markup)</div>"
        }
        let palette = appearance.palette
        // The drawing comes from a web page, so only the script here may run.
        let nonce = UUID().uuidString
        return """
            <!doctype html><html><head><meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1, maximum-scale=12, viewport-fit=cover">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; \
            img-src \(ReaderCaptureArchive.scheme): https: http: data: blob:; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'">
            <style>
            html { background: \(palette.bgHex); color: \(palette.txHex); color-scheme: \(palette.isDark ? "dark" : "light"); }
            body { margin: 0; display: grid; place-items: center; min-width: 100vw; min-height: 100vh; width: max-content; }
            #image { display: block; width: 100vw; height: 100vh; object-fit: contain; cursor: zoom-in;
              touch-action: pan-x pan-y pinch-zoom; -webkit-user-select: none; }
            .zoomed #image { cursor: zoom-out; }
            #image > svg { display: block; width: 100%; height: 100%; }
            </style></head><body>\(content)
            <script nonce="\(nonce)">\(script)</script></body></html>
            """
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Fits the image to the screen. Pinching is WebKit's own; a double tap,
    /// or a click, zooms to the place it is on, and back.
    private static let script = """
        (() => {
          const image = document.getElementById('image');
          const drawing = image.querySelector('svg');
          let isZoomed = false;
          // Not innerWidth, which a pinch changes.
          const room = () => [document.documentElement.clientWidth, document.documentElement.clientHeight];

          const sides = () => {
            if (!drawing) return image.naturalWidth ? [image.naturalWidth, image.naturalHeight] : room();
            const view = drawing.viewBox.baseVal;
            return view && view.width && view.height ? [view.width, view.height] : room();
          };
          const fitted = () => {
            const [width, height] = sides();
            const [across, down] = room();
            const scale = Math.min(across / width, down / height);
            return [width * scale, height * scale];
          };
          const lay = (scale) => {
            const [width, height] = fitted();
            image.style.width = `${width * scale}px`;
            image.style.height = `${height * scale}px`;
          };
          const fit = () => {
            isZoomed = false;
            document.body.classList.remove('zoomed');
            // Out of the way, so that no scroll bars take part of the room.
            image.style.width = image.style.height = '0';
            lay(1);
          };
          const toggle = (x, y) => {
            if (isZoomed) { fit(); return; }
            const box = image.getBoundingClientRect();
            const across = (x - box.left) / box.width;
            const down = (y - box.top) / box.height;
            // Something long and narrow is first of all made as wide as the screen.
            const [wide, high] = room();
            const toFill = wide / box.width;
            isZoomed = true;
            document.body.classList.add('zoomed');
            lay(toFill > 1.5 ? toFill : 2.5);
            const larger = image.getBoundingClientRect();
            scrollBy(larger.left + larger.width * across - wide / 2, larger.top + larger.height * down - high / 2);
          };

          const pinched = () => (window.visualViewport ? visualViewport.scale : 1) > 1.01;
          // Fingers are followed below: WebKit keeps the second tap of two to itself.
          image.addEventListener('click', (event) => {
            if (event.pointerType === 'mouse') toggle(event.clientX, event.clientY);
          });

          // Pulled down while all of it shows, the image goes away.
          let start = null;
          let lastTap = null;
          const moved = (event) => {
            const touch = event.changedTouches[0];
            return [touch.clientX - start.x, touch.clientY - start.y];
          };
          const pull = (event) => {
            const [x, y] = moved(event);
            return start.canPull && y > 0 && Math.abs(x) < y ? y : 0;
          };
          addEventListener('touchstart', (event) => {
            image.style.transform = '';
            if (event.touches.length > 1) { start = lastTap = null; return; }
            const touch = event.touches[0];
            start = { x: touch.clientX, y: touch.clientY, time: event.timeStamp, canPull: !isZoomed && !pinched() };
          }, { passive: true });
          addEventListener('touchmove', (event) => {
            if (start) image.style.transform = `translateY(${pull(event)}px)`;
          }, { passive: true });
          addEventListener('touchend', (event) => {
            if (!start) return;
            const pulled = pull(event);
            const isTap = Math.hypot(...moved(event)) < 10 && event.timeStamp - start.time < 300;
            const tap = isTap ? start : null;
            start = null;
            image.style.transform = '';
            if (pulled > 110) { location.href = 'stower-reader://\(closeHost)'; return; }
            if (tap && lastTap && tap.time - lastTap.time < 400 && Math.hypot(tap.x - lastTap.x, tap.y - lastTap.y) < 40) {
              lastTap = null;
              if (!pinched()) toggle(tap.x, tap.y);
            } else {
              lastTap = tap;
            }
          });
          addEventListener('touchcancel', () => { start = null; image.style.transform = ''; });

          const showFullSize = () => {
            const address = image.dataset.fullSize;
            if (!address || image.naturalWidth >= \(detailedWidth)) return;
            const full = new Image();
            full.onload = () => {
              if (full.naturalWidth > image.naturalWidth * 1.1) image.src = full.src;
            };
            full.src = address;
          };
          const show = async () => {
            fit();
            if (!drawing) {
              await image.decode().catch(() => {});
              showFullSize();
            }
            // By the second frame, the first one with the image has been drawn.
            requestAnimationFrame(() => requestAnimationFrame(() => { location.href = 'stower-reader://\(drawnHost)'; }));
          };
          let last = room();
          addEventListener('resize', () => {
            const size = room();
            if (size[0] === last[0] && size[1] === last[1]) return;
            last = size;
            fit();
          });
          if (drawing || image.complete) { show(); } else { image.addEventListener('load', show, { once: true }); }
        })();
        """
}
