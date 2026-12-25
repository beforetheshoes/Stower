import Foundation
import StowerData

/// The photo drawn above an article that does not open with one itself.
///
/// The text shown while an article is being saved and the copy that takes
/// its place both ask here, so the photo does not come and go between them.
enum LeadPhoto {
    /// The address to draw above `document`, or nil when the article shows
    /// the photo itself, or there is none to show.
    static func address(_ hero: String?, above document: ReaderDocument) -> String? {
        guard let hero, ReaderDocumentHTMLBuilder.isSafeHTTPURL(hero), !isNamedAsLogo(hero),
              !opensWithVideoCard(document), !opens(document, with: hero)
        else { return nil }
        return hero
    }

    /// Whether the article has the photo near its top. The same picture is
    /// often stored a second time for sharing, under another name, so a
    /// large picture with no more than a line or two above it counts too.
    private static func opens(_ document: ReaderDocument, with hero: String) -> Bool {
        let identity = mediaIdentity(hero)
        var paragraphs = 0
        var isAtTop = true
        for block in document.blocks.prefix(8) {
            switch block {
            case .figure(let media):
                if mediaIdentity(media.sourceURL) == identity || (isAtTop && media.width ?? 0 >= 600) {
                    return true
                }
            case .heading, .horizontalRule:
                break
            case .paragraph(let inlines):
                paragraphs += 1
                if paragraphs > 1 || inlineText(inlines).count > 200 { isAtTop = false }
            default:
                isAtTop = false
            }
        }
        return false
    }

    /// A YouTube card shows the same thumbnail at full width.
    private static func opensWithVideoCard(_ document: ReaderDocument) -> Bool {
        guard case .video(let media) = document.blocks.first else { return false }
        return media.providerName == "YouTube"
    }

    /// Sites without a photo for an article often name their logo instead.
    private static func isNamedAsLogo(_ address: String) -> Bool {
        let name = URL(string: address)?.lastPathComponent.lowercased() ?? ""
        return name.split { !$0.isLetter }.contains { $0 == "logo" || $0 == "favicon" }
    }
}

extension RenderedArticleExtraction {
    /// Puts the lead photo in the header of the copy that is saved, where
    /// the archive takes it in with the rest of the page.
    mutating func addLeadPhoto(above document: ReaderDocument) {
        guard let address = LeadPhoto.address(heroImageURL, above: document),
              let end = readerHTML.range(of: "</header>")
        else { return }
        let source = ReaderDocumentHTMLBuilder.attrEscape(address)
        readerHTML.insert(contentsOf: "<img class=\"stower-hero\" src=\"\(source)\" alt=\"\">", at: end.lowerBound)
    }

    /// Takes the lead photo out again if it did not arrive, or is too small
    /// to be a photo. Only the page that loaded it knows.
    static let dropUnusableLeadPhotoJavaScript = """
        (() => {
          const photo = document.querySelector('.stower-header .stower-hero');
          if (photo && !(photo.complete && photo.naturalWidth >= 200 && photo.naturalHeight >= 100)) photo.remove();
          return true;
        })()
        """
}
