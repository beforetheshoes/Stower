import Foundation
#if canImport(UIKit)
import UIKit
public typealias PlatformFont = UIFont
public typealias PlatformColor = UIColor
#elseif canImport(AppKit)
import AppKit
public typealias PlatformFont = NSFont
public typealias PlatformColor = NSColor
#endif
import StowerData
import SwiftUI

extension ReaderAppearanceSettings {
    public var bodyFont: Font {
        .custom(familyName, size: fontSize, relativeTo: .body)
    }

    public var listFont: Font {
        .custom(familyName, size: max(fontSize - 1, 12), relativeTo: .body)
    }

    public var codeFont: Font {
        .custom("Menlo", size: max(fontSize - 3, 11), relativeTo: .footnote)
    }

    public func headingFont(for level: Int, baseSize: Double) -> Font {
        let multiplier: Double
        let weight: Font.Weight

        switch level {
        case 1:
            multiplier = 2.05
            weight = .bold
        case 2:
            multiplier = 1.65
            weight = .semibold
        case 3:
            multiplier = 1.4
            weight = .semibold
        default:
            multiplier = 1.2
            weight = .semibold
        }

        return .custom(familyName, size: max(baseSize * multiplier, 14), relativeTo: .title).weight(weight)
    }

    public var familyName: String {
        switch fontStyle {
        case .newYork:
            return "NewYork"
        case .timesNewRoman:
            return "Times New Roman"
        case .helveticaNeue:
            return "Helvetica Neue"
        case .avenirNext:
            return "Avenir Next"
        case .menlo:
            return "Menlo"
        }
    }

    public var textAlignment: TextAlignment {
        switch justification {
        case .leading:
            return .leading
        case .justified:
            return .leading
        }
    }

    // MARK: - Color tokens (palette forwards)
    //
    // Every color used by the reader screen comes from the Flexoki palette
    // resolved from `background/primaryAccent/secondaryAccent`. The
    // convenience properties below keep existing call sites compiling while
    // routing through a single source of truth.

    public var backgroundColor: Color { palette.bg }
    public var surfaceColor: Color { palette.bg2 }
    public var primaryTextColor: Color { palette.tx }
    public var secondaryTextColor: Color { palette.tx2 }
    public var faintTextColor: Color { palette.tx3 }
    public var borderColor: Color { palette.ui }
    public var accentColor: Color { palette.primary }

    var italicFamilyName: String {
        switch fontStyle {
        case .newYork:
            return "NewYork-Italic"
        case .timesNewRoman:
            return "Times New Roman Italic"
        case .helveticaNeue:
            return "HelveticaNeue-Italic"
        case .avenirNext:
            return "AvenirNext-Italic"
        case .menlo:
            return "Menlo-Italic"
        }
    }

    public func platformFont(for role: ReaderInlineTextRole, baseSize: Double) -> PlatformFont {
        let family = role.isItalic ? italicFamilyName : familyName
        let size: CGFloat
        switch role {
        case .body:
            size = baseSize
        case .list:
            size = max(baseSize - 1, 12)
        case .blockquote:
            size = baseSize
        case .heading(let level):
            let multiplier: Double
            switch level {
            case 1:
                multiplier = 2.05
            case 2:
                multiplier = 1.65
            case 3:
                multiplier = 1.4
            default:
                multiplier = 1.2
            }
            size = max(baseSize * multiplier, 14)
        }
        #if canImport(UIKit)
        return UIFont(name: family, size: size) ?? UIFont.systemFont(ofSize: size)
        #elseif canImport(AppKit)
        return NSFont(name: family, size: size) ?? NSFont.systemFont(ofSize: size)
        #endif
    }

    public func platformTextColor(for role: ReaderInlineTextRole) -> PlatformColor {
        #if canImport(UIKit)
        switch role {
        case .blockquote:
            return UIColor(secondaryTextColor)
        case .body, .list, .heading:
            return UIColor(primaryTextColor)
        }
        #elseif canImport(AppKit)
        switch role {
        case .blockquote:
            return NSColor(secondaryTextColor)
        case .body, .list, .heading:
            return NSColor(primaryTextColor)
        }
        #endif
    }

    /// CSS string that applies the reader theme to a WebView. All colors are
    /// exposed as CSS custom properties so the shared `<style>` template
    /// reads exactly like the native palette tokens.
    ///
    /// `insets` are the platform safe-area insets the web view is drawn
    /// under. The reader view ignores the safe area so that hiding the
    /// toolbar never resizes the page; instead the bar height becomes body
    /// padding, a top fade stands in for the system scroll-edge effect, and
    /// `scroll-padding-top` keeps restored positions from landing under the
    /// bar.
    public func readerCSS(
        pageWidth: CGFloat,
        fontScale: Double = 1,
        insets: ReaderInsets = .zero
    ) -> String {
        let p = palette
        let font = cssFont
        let policy = ReaderLineWidthPolicy(viewportWidth: Double(pageWidth))
        let columnWidth = policy.clamped(lineWidth)
        let colorScheme = p.isDark ? "dark" : "light"
        let topInset = Int(max(0, insets.top.rounded()))
        let bottomInset = Int(max(0, insets.bottom.rounded()))
        let noticeHeight = Int(max(0, insets.notice.rounded()))
        // Short lines set to both edges leave gaps as wide as words unless
        // long words can be divided.
        let hyphenation = justification == .justified
            ? """
            p, li, blockquote, dd { -webkit-hyphens: auto; hyphens: auto; }
            h1, h2, h3, h4, h5, h6, figcaption, .stower-header p, .stower-caption, td, th, pre, code { text-align: left; -webkit-hyphens: manual; hyphens: manual; }
            """
            : ""
        let topFade = topInset > 0
            ? """
            body::before {
              content: "";
              position: fixed;
              top: 0; left: 0; right: 0;
              height: \(topInset)px;
              pointer-events: none;
              z-index: 2147483647;
              background: linear-gradient(to bottom, var(--stower-bg) 0%, var(--stower-bg) 55%, transparent 100%);
            }
            """
            : ""

        return """
        :root {
          color-scheme: \(colorScheme);
          --stower-bg: \(p.bgHex);
          --stower-bg2: \(p.bg2Hex);
          --stower-ui: \(p.uiHex);
          --stower-tx: \(p.txHex);
          --stower-tx2: \(p.tx2Hex);
          --stower-tx3: \(p.tx3Hex);
          --stower-primary: \(p.primaryHex);
          --stower-primary-muted: \(p.primaryMutedHex);
          --stower-primary-wash: \(p.primaryWashHex);
          --stower-secondary: \(p.secondaryHex);
          --stower-secondary-muted: \(p.secondaryMutedHex);
        }
        html, body {
          background-color: var(--stower-bg) !important;
          color: var(--stower-tx) !important;
          font-family: \(font), -apple-system, serif !important;
          font-size: \(fontSize * max(fontScale, 0.75))px !important;
          line-height: \(1.4 + lineSpacing / 20) !important;
          width: 100% !important;
          max-width: 100% !important;
          margin: 0 !important;
          overflow-x: hidden !important;
          overscroll-behavior-x: none !important;
          touch-action: pan-y pinch-zoom !important;
          word-break: break-word;
          text-align: \(justification == .justified ? "justify" : "left") !important;
        }
        html {
          scroll-padding-top: \(topInset + 8)px !important;
        }
        body {
          padding: \(topInset + noticeHeight + 20)px 20px \(bottomInset + 60)px 20px !important;
          box-sizing: border-box !important;
        }
        \(topFade)
        \(hyphenation)
        /* Two container shapes reach this stylesheet: `.stower-article` from
           ReaderDocumentHTMLBuilder, and `#stower-reader-document` from a
           native web capture. This CSS replaces whatever the page shipped
           with, so a rule that names only one of them leaves the other with
           no measure at all — captured articles ran the full width of the
           window, which is unreadable on iPad and Mac and stretched every
           image to match. */
        .stower-article, #stower-reader-document {
          width: 100% !important;
          max-width: \(columnWidth)px !important;
          margin: 0 auto !important;
          overflow-x: clip !important;
          box-sizing: border-box !important;
        }
        /* Baseline media/figure treatment. The structured path layers its own
           richer rules on top via the separate runtime stylesheet; captured
           articles have only this. */
        figure { margin: 1.6em 0 !important; }
        figure img, figure video, figure picture { display: block; margin: 0 auto; }
        /* Many sites put a picture in a plain div or paragraph instead.
           `:where` leaves the rules for figures and the header in charge. */
        :where(img[\(ReaderLonePicture.attribute)]) { display: block; margin: 0.5em auto; }
        figcaption {
          font-size: 0.85em;
          opacity: 0.72;
          text-align: center;
          line-height: 1.45;
          margin-top: 0.5em;
        }
        video, picture { max-width: 100% !important; height: auto !important; }
        /* Wide tables and long code lines scroll inside their own box rather
           than forcing the whole document sideways, or breaking words. */
        table { display: block; overflow-x: auto; word-break: normal; }
        pre { white-space: pre; }
        a { color: var(--stower-primary) !important; text-decoration-color: color-mix(in srgb, var(--stower-primary) 45%, transparent); }
        a:hover { color: var(--stower-primary-muted) !important; }
        pre, code { background: var(--stower-bg2) !important; color: var(--stower-tx) !important; border-radius: 6px; }
        pre { padding: 12px; overflow-x: auto; }
        code { padding: 0 4px; }
        blockquote {
          border-left: 4px solid var(--stower-secondary);
          padding-left: 14px;
          margin-left: 0;
          color: var(--stower-tx2) !important;
          font-style: italic;
        }
        hr { border: none; border-top: 1px solid var(--stower-ui); margin: 2em 0; }
        h1, h2, h3, h4, h5, h6 { color: var(--stower-tx) !important; line-height: 1.25; text-align: left; text-wrap: pretty; margin: 1.7em 0 0.5em; }
        h1 { font-size: 1.7em; line-height: 1.18; }
        h2 { font-size: 1.4em; }
        h3 { font-size: 1.2em; }
        h4, h5, h6 { font-size: 1.05em; }
        /* Many sites link each heading to itself. */
        h2 a, h3 a, h4 a, h5 a, h6 a { color: inherit !important; text-decoration: none; }
        /* The header of a captured article. */
        #stower-reader-document .stower-header { margin-bottom: 1.8em; padding-bottom: 1.1em; border-bottom: 1px solid var(--stower-ui); }
        #stower-reader-document .stower-header h1 { margin: 0 0 0.4em; }
        #stower-reader-document .stower-header p { margin: 0; line-height: 1.45; text-align: left; }
        #stower-reader-document .stower-header .stower-site { font-size: 0.8em; font-weight: 600; color: var(--stower-primary); margin-bottom: 0.6em; }
        #stower-reader-document .stower-header .stower-deck { font-size: 1.1em; color: var(--stower-tx2); margin-bottom: 0.8em; }
        #stower-reader-document .stower-header .stower-meta { font-size: 0.8em; color: var(--stower-tx2); }
        #stower-reader-document .stower-header .stower-hero { display: block; width: 100%; max-height: 400px; object-fit: cover; border-radius: 14px; margin: 1em 0 0; }
        .stower-caption { font-size: 0.85em; line-height: 1.45; opacity: 0.72; text-align: center; margin: 0.5em 0 1.6em; }
        .stower-caption + .stower-caption, :has(.stower-caption) + .stower-caption { margin-top: -1.2em; }
        .stower-credit { display: block; }
        pre code { padding: 0; }
        /* A footnote number must not push its line away from the others. */
        sup, sub { font-size: 0.72em; line-height: 0; }
        .stower-embed-launcher { padding: 0.9em 1em; border: 1px solid var(--stower-ui); border-radius: 8px; }
        table[class*=equation], [class*=equation] table { margin: 1em 0; }
        [class*=equation] td, table[class*=equation] td { border: none; }
        img { max-width: 100% !important; height: auto !important; border-radius: 8px; }
        table { width: 100% !important; border-collapse: collapse; }
        td, th { border: 1px solid var(--stower-ui); padding: 6px 10px; color: var(--stower-tx); }
        th { background: var(--stower-bg2); }
        ::selection { background: var(--stower-primary-wash); color: var(--stower-tx); }
        nav, header:not(.stower-header), footer, .sidebar, .comments, .share, .related, [role="banner"], [role="navigation"] {
          display: none !important;
        }
        """
    }

    private var cssFont: String {
        switch fontStyle {
        case .newYork:
            // The system serif has no family name WebKit will look up.
            return "ui-serif, 'New York'"
        case .timesNewRoman:
            return "'Times New Roman'"
        case .helveticaNeue:
            return "'Helvetica Neue'"
        case .avenirNext:
            return "'Avenir Next'"
        case .menlo:
            return "Menlo"
        }
    }
}

/// Role enum exposed for use across Reader files.
public enum ReaderInlineTextRole: Equatable {
    case body
    case list
    case blockquote
    case heading(level: Int)

    public var isItalic: Bool {
        switch self {
        case .blockquote:
            return true
        case .body, .list, .heading:
            return false
        }
    }
}

extension ReaderJustification {
    public var displayName: String {
        switch self {
        case .leading:
            return "Left"
        case .justified:
            return "Justified"
        }
    }
}

/// Safe-area insets the reader web view is drawn beneath.
public struct ReaderInsets: Equatable, Sendable {
    public var top: CGFloat
    public var bottom: CGFloat
    /// Space left free above the article for a notice. It is part of the
    /// page and scrolls with it, where the insets stay in place.
    public var notice: CGFloat

    public init(top: CGFloat, bottom: CGFloat, notice: CGFloat = 0) {
        self.top = top
        self.bottom = bottom
        self.notice = notice
    }

    public static let zero = ReaderInsets(top: 0, bottom: 0)
}
