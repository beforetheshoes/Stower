import ComposableArchitecture
import StowerData
import SwiftUI

/// The day's older saves as a row of small cards above the Inbox.
struct LibraryShelfView: View {
    let store: StoreOf<LibraryShelfFeature>

    @Environment(\.flexokiPalette)
    private var palette
    @ScaledMetric(relativeTo: .subheadline)
    private var cardWidth = 230.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("From your Library")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.tx2)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(store.articles) { article in
                        card(article)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .padding(.vertical, 4)
    }

    private func card(_ article: ShelfArticle) -> some View {
        Button {
            store.send(.articleTapped(article.id))
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(article.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.tx)
                    .lineLimit(2)
                    // Room for the menu over the corner.
                    .padding(.trailing, 20)
                if let point = article.point {
                    Text(point)
                        .font(.caption)
                        .foregroundStyle(palette.tx2)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Text(Self.detail(article))
                    .font(.caption)
                    .foregroundStyle(palette.tx2)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .padding(10)
            .frame(width: cardWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(palette.bg2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            // The list has the cards' color on iPad and the Mac.
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(palette.ui) }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Self.spoken(article))
        .accessibilityAction(named: "Not Interested") { store.send(.notInterestedTapped(article.id)) }
        .overlay(alignment: .topTrailing) {
            Menu("More", systemImage: "ellipsis") {
                menuItems(article)
            }
            .labelStyle(.iconOnly)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .font(.caption)
            .foregroundStyle(palette.tx2)
            .padding(10)
            .contentShape(Rectangle())
            .fixedSize()
            // The card's own actions say the same.
            .accessibilityHidden(true)
        }
        .contextMenu { menuItems(article) }
    }

    @ViewBuilder
    private func menuItems(_ article: ShelfArticle) -> some View {
        Button("Open", systemImage: "doc.text") { store.send(.articleTapped(article.id)) }
        Button("Not Interested", systemImage: "hand.thumbsdown") {
            store.send(.notInterestedTapped(article.id))
        }
    }

    static func detail(_ article: ShelfArticle) -> String {
        let saved = article.savedAt.formatted(.dateTime.month(.abbreviated).year())
        let lead = article.isStarred ? "★ Saved \(saved)" : "Saved \(saved)"
        return [lead, article.siteName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func spoken(_ article: ShelfArticle) -> String {
        [article.title, article.point.map { "AI summary: \($0)" }, article.isStarred ? "Starred" : nil, article.siteName]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}
