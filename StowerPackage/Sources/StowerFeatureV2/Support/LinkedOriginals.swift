import Foundation
import WebKit

/// Finds the full-size version of images an article shows small.
///
/// A table or a map is often on the page as a picture too small to read,
/// which opens larger when it is clicked. Saved as it stands on the page, no
/// amount of zooming would make it readable, so Reader View gets the image
/// it leads to instead.
enum LinkedOriginals {
    /// Holds the address of the larger image. Extraction puts it in place.
    static let attribute = "data-stower-original"
    /// The width from which an image is detailed enough to be zoomed.
    private static let detailedWidth = 1200

    /// Marks the images that link to a larger version of themselves. Each of
    /// those is loaded first: an address that ends like an image's can also
    /// be a page about it.
    @MainActor
    static func mark(in webView: WKWebView, within seconds: Int = 6) async {
        let script = #"""
            const found = [];
            for (const image of document.images) {
              const link = image.closest('a[href]');
              if (!link || !image.complete || image.naturalWidth < 100 || image.naturalWidth >= detailed) continue;
              let address;
              try { address = new URL(link.href); } catch { continue; }
              if (!/^https?:$/.test(address.protocol) || !/\.(jpe?g|png|webp|avif)$/i.test(address.pathname)) continue;
              if (address.href !== image.src) found.push([image, address.href]);
            }
            const loads = found.slice(0, 40).map(([image, address]) => new Promise((resolve) => {
              const original = new Image();
              original.onload = () => {
                const pixels = original.naturalWidth * original.naturalHeight;
                // The same picture, larger, and not so large that it cannot be shown.
                const shape = (original.naturalWidth / original.naturalHeight) / (image.naturalWidth / image.naturalHeight);
                if (original.naturalWidth > image.naturalWidth * 1.3 && Math.abs(shape - 1) < 0.05 && pixels < 40e6) {
                  image.setAttribute(attribute, address);
                }
                resolve();
              };
              original.onerror = resolve;
              original.src = address;
            }));
            if (loads.length) await Promise.race([Promise.all(loads), new Promise((resolve) => setTimeout(resolve, seconds * 1000))]);
            return true;
            """#
        _ = try? await webView.callAsyncJavaScript(
            script,
            arguments: ["attribute": attribute, "detailed": detailedWidth, "seconds": seconds],
            contentWorld: .defaultClient
        )
    }
}
