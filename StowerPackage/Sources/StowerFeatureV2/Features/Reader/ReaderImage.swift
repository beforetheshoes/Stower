import Foundation
import ImageIO
import WebKit

/// An image in an article that the reader tapped to see larger.
public struct ReaderImage: Equatable, Sendable {
    enum Picture: Equatable, Sendable {
        /// An image the page loaded from an address, with its bytes when
        /// they come from the saved copy of the article.
        case file(address: String, saved: ReaderCaptureArchive.Resource?)
        /// A drawing that is part of the page itself.
        case drawing(markup: String)
    }

    var picture: Picture
    /// What the article says the image shows.
    var label: String
    /// The image at its full size, when the article links to that.
    var fullSizeAddress: String?
}

/// Lets a tap on an image in Reader View open it larger.
enum ReaderImageTap {
    /// Tells the app that an image was tapped. Which one is asked for next
    /// (`tapped`), since a drawing does not fit in an address.
    static let host = "enlarge-image"

    /// Goes before the script that shows and hides the toolbar, which leaves
    /// alone a tap that has been answered.
    static let script = """
        (function() {
            if (window.__stowerImageTapInstalled) { return; }
            window.__stowerImageTapInstalled = true;

            var imageFile = /\\.(jpe?g|png|webp|gif|avif|svg)$/i;

            function linkOf(element) {
                var link = element.closest('a[href]');
                if (!link) { return null; }
                try { return new URL(link.getAttribute('href'), document.baseURI); } catch (_) { return null; }
            }

            // The image to enlarge for a tap on `target`. One that links to
            // another page stays a link, and icons are not worth a closer look.
            function imageAt(target) {
                if (!target || !target.closest) { return null; }
                var image = target.closest('img');
                if (!image) {
                    image = target.closest('svg');
                    while (image && image.parentElement && image.parentElement.closest('svg')) {
                        image = image.parentElement.closest('svg');
                    }
                }
                if (!image || image.closest('button, summary, .stower-yt')) { return null; }
                // Pages of a document fill the screen, and have a viewer of their own.
                if (/^pdf-page-/.test(image.getAttribute('src') || '')) { return null; }
                if (image.localName === 'img' && !image.naturalWidth) { return null; }
                var box = image.getBoundingClientRect();
                if (box.width < 100 || box.height < 50) { return null; }
                var link = linkOf(image);
                if (image.closest('a[href]') && !(link && imageFile.test(link.pathname))) { return null; }
                return image;
            }

            function describe(image) {
                var link = linkOf(image);
                var result = {
                    label: image.getAttribute('alt') || image.getAttribute('aria-label') || '',
                    fullSize: link && /^https?:$/.test(link.protocol) ? link.href : ''
                };
                if (image.localName === 'img') {
                    result.address = image.currentSrc || image.src;
                    return result;
                }
                var box = image.getBoundingClientRect();
                var copy = image.cloneNode(true);
                if (!copy.hasAttribute('viewBox')) { copy.setAttribute('viewBox', '0 0 ' + box.width + ' ' + box.height); }
                copy.setAttribute('width', box.width);
                copy.setAttribute('height', box.height);
                copy.removeAttribute('style');
                result.markup = new XMLSerializer().serializeToString(copy);
                return result;
            }

            var tapped = null;
            window.stowerTappedImage = function() {
                var image = tapped;
                tapped = null;
                return image && describe(image);
            };

            document.addEventListener('click', function(e) {
                if (e.defaultPrevented || e.metaKey || e.ctrlKey) { return; }
                if (window.getSelection && String(window.getSelection()).length > 0) { return; }
                var image = imageAt(e.target);
                if (!image) { return; }
                e.preventDefault();
                tapped = image;
                window.location.href = 'stower-reader://\(host)';
            });
            document.addEventListener('mouseover', function(e) {
                var image = imageAt(e.target);
                if (image) { image.style.cursor = 'zoom-in'; }
            });
        })();
        """

    @MainActor
    static func install(on page: WebPage) async {
        _ = try? await page.callJavaScript(script)
    }

    /// The image last tapped on `page`, with what its saved copy has of it.
    @MainActor
    static func tapped(on page: WebPage) async -> ReaderImage? {
        let answer = try? await page.callJavaScript("return window.stowerTappedImage ? window.stowerTappedImage() : null;")
        guard let answer = answer as? [String: Any] else { return nil }
        let handler = ReaderPagePool.shared.captureHandler(for: page)
        return ReaderImage(answer) { handler?.resource(at: $0) }
    }
}

extension ReaderImage {
    /// - Parameter answer: What `stowerTappedImage` returned.
    init?(_ answer: [String: Any], savedResource: (URL) -> ReaderCaptureArchive.Resource?) {
        if let markup = answer["markup"] as? String {
            picture = .drawing(markup: markup)
        } else if let address = answer["address"] as? String, let url = URL(string: address) {
            let saved = url.scheme == ReaderCaptureArchive.scheme ? savedResource(url) : nil
            picture = .file(address: address, saved: saved)
        } else {
            return nil
        }
        label = answer["label"] as? String ?? ""
        fullSizeAddress = (answer["fullSize"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The saved image at about the size of a screen, or nil for one only a
    /// web page can show.
    @concurrent
    func preview() async -> CGImage? {
        guard case let .file(_, saved?) = picture,
              let source = CGImageSourceCreateWithData(saved.data as CFData, nil)
        else { return nil }
        var options = [CFString: Any]()
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        options[kCGImageSourceCreateThumbnailWithTransform] = true
        options[kCGImageSourceShouldCacheImmediately] = true
        options[kCGImageSourceThumbnailMaxPixelSize] = 2000
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
