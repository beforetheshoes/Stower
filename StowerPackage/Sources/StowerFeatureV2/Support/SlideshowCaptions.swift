import Foundation
import WebKit

/// Finds the captions of the pictures in a slideshow that shows one of them
/// at a time.
///
/// The other captions are only in the page's scripts, so the slideshow is
/// taken through its pictures with its own "Next" button, and back to where
/// it was.
enum SlideshowCaptions {
    /// Marks each picture with its caption, for extraction to print under it.
    /// Only a slideshow that says it is one, and whose every picture came by,
    /// is marked.
    @MainActor
    static func mark(in webView: WKWebView, within seconds: Double = 6) async {
        let script = #"""
            const deadline = performance.now() + seconds * 1000;
            // Timers of a page that is not on screen run once a second.
            const turn = () => new Promise((resolve) => {
              const channel = new MessageChannel();
              channel.port1.onmessage = () => { channel.port1.close(); resolve(); };
              channel.port2.postMessage(null);
            });
            const until = async (condition, milliseconds) => {
              const end = Math.min(deadline, performance.now() + milliseconds);
              while (!condition()) {
                if (performance.now() > end) return false;
                await turn();
              }
              return true;
            };

            for (const show of document.querySelectorAll('[aria-roledescription="carousel" i]')) {
              const button = (name) => [...show.querySelectorAll('button')].find((one) =>
                name.test((one.getAttribute('aria-label') || one.textContent).trim()) && !(one.form && one.type === 'submit'));
              const next = button(/^next\b/i);
              const previous = button(/^prev(ious)?\b/i);
              const photos = [...show.querySelectorAll('img')].filter((image) =>
                !next?.contains(image) && !previous?.contains(image) && image.complete && image.naturalWidth > 200);
              if (!next || photos.length < 2 || photos.length > 30) continue;

              const slideOf = (photo) => {
                let slide = photo;
                while (slide.parentElement !== show && photos.every((other) => other === photo || !slide.parentElement.contains(other))) {
                  slide = slide.parentElement;
                }
                return slide;
              };
              const slides = photos.map(slideOf);
              const caption = () => [...show.querySelectorAll('figcaption')]
                .filter((one) => !slides.some((slide) => slide.contains(one)))
                .map((one) => one.textContent.replace(/\s+/g, ' ').trim()).join(' ');
              const shown = () => {
                const visible = photos.filter((photo) => !photo.closest('[aria-hidden="true"], [inert]')
                  && photo.checkVisibility({ visibilityProperty: true, opacityProperty: true }));
                return visible.length === 1 ? visible[0] : null;
              };

              const first = shown();
              if (!first || !caption()) continue;
              const move = async (control) => {
                const before = shown();
                const words = caption();
                control.click();
                if (!await until(() => shown() && shown() !== before, 700)) return false;
                await until(() => caption() !== words, 100);
                return true;
              };

              const captions = new Map([[first, caption()]]);
              while (captions.size < photos.length && await move(next) && !captions.has(shown())) {
                captions.set(shown(), caption());
              }
              for (let step = 0; step < photos.length && shown() !== first; step += 1) {
                if (!await move(next.disabled && previous ? previous : next)) break;
              }

              if (captions.size !== photos.length) continue;
              if (new Set(captions.values()).size === 1) {
                show.setAttribute(attribute, caption());
              } else {
                for (const [photo, words] of captions) photo.setAttribute(attribute, words);
              }
            }
            return true;
            """#
        _ = try? await webView.callAsyncJavaScript(
            script,
            arguments: ["attribute": RenderedArticleExtractor.slideCaptionAttribute, "seconds": seconds],
            contentWorld: .defaultClient
        )
    }
}
