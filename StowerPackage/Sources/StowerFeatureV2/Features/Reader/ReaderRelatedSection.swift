import Foundation
import StowerData
import WebKit

/// Puts "Related in your Library" on the page, after the article.
///
/// It is added to the page that is shown and is in neither the document nor
/// the saved HTML, so reading aloud and EPUB export never meet it. It has no
/// block index, and the progress script leaves its height out, so the
/// article still ends where its text does.
enum ReaderRelatedSection {
    /// Where the page goes when one is tapped. Refused by
    /// `ReaderNavigationDecider`, which reports it instead.
    static let host = "related"
    static let elementID = "stower-related"

    /// The article a tap asked for.
    static func itemID(from url: URL) -> UUID? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first { $0.name == "item" }?
            .value
            .flatMap(UUID.init(uuidString:))
    }

    /// Shows `articles`, in place of any shown before.
    @MainActor
    static func show(_ articles: [RelatedArticle], on page: WebPage) async {
        let rows = articles.map { [$0.id.uuidString, $0.title, $0.point ?? "", $0.siteName ?? ""] }
        _ = try? await page.callJavaScript(script, arguments: ["rows": rows])
    }

    private static let css = """
        #\(elementID) {
          padding-top: 2.2em; margin: 0; display: flow-root;
          font-family: -apple-system, system-ui, sans-serif; text-align: left;
        }
        #\(elementID) h2 {
          margin: 0 0 0.4em; padding-top: 1.1em; border-top: 1px solid var(--stower-ui);
          font-size: 0.8em; font-weight: 600; font-family: inherit;
        }
        #\(elementID) a {
          display: block; padding: 0.7em 0; text-decoration: none; color: var(--stower-tx) !important;
        }
        #\(elementID) a + a { border-top: 1px solid var(--stower-ui); }
        #\(elementID) .title { display: block; font-size: 0.9em; font-weight: 600; line-height: 1.3; }
        #\(elementID) .detail {
          display: block; margin-top: 0.2em; font-size: 0.8em; line-height: 1.4; color: var(--stower-tx2);
        }
        """

    /// Titles and points go in as text, never as markup.
    private static let script = """
        var old = document.getElementById('\(elementID)');
        if (old) { old.remove(); }
        var home = document.getElementById('stower-reader-document') || document.querySelector('.stower-article');
        if (!home || rows.length === 0) { return; }
        var section = document.createElement('section');
        section.id = '\(elementID)';
        section.setAttribute('aria-label', 'Related in your Library');
        var style = document.createElement('style');
        style.textContent = `\(css)`;
        var heading = document.createElement('h2');
        heading.textContent = 'Related in your Library';
        section.append(style, heading);
        for (const [id, name, ...details] of rows) {
            var link = document.createElement('a');
            link.href = 'stower-reader://\(host)?item=' + id;
            var title = document.createElement('span');
            title.className = 'title';
            title.textContent = name;
            link.append(title);
            for (const text of details) {
                if (!text) { continue; }
                var detail = document.createElement('span');
                detail.className = 'detail';
                detail.textContent = text;
                link.append(detail);
            }
            section.append(link);
        }
        home.append(section);
        """
}
