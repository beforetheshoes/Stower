import Foundation

/// The sections of an article that its page shows only once they are
/// pressed: the steps of a guide, the answers to common questions.
///
/// They are part of the article, and the reader has nothing to press, so it
/// shows them open under their names. Most of what a page hides is something
/// else, and stays out: menus, a second copy for telephones, the answers of a
/// quiz, and what a site keeps for its subscribers. A section counts when a
/// control that can be seen in the article opens it, and it stands beside
/// that control.
enum FoldedSections {
    /// Marks the sections on the page. Marks from before are taken away.
    static let markJavaScript = definitionJavaScript + "stowerFolds.mark();"

    static let forgetJavaScript = "globalThis.stowerFolds?.forget();"

    /// The page's HTML with its sections open. The page is left as it is.
    static let openedPageJavaScript = definitionJavaScript
        + "stowerFolds.open(document.cloneNode(true)).documentElement.outerHTML;"

    /// Defines `stowerFolds.open(copy)`, for a script that has made a copy of
    /// the page.
    static let definitionJavaScript: String = {
        let file = Bundle.module.url(forResource: "FoldedSections", withExtension: "js")
        return file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "globalThis.stowerFolds = { mark: () => 0, forget: () => {}, open: (page) => page };\n"
    }()
}
