import ComposableArchitecture
import Foundation
import StowerData

/// "Related in your Library", after the end of the article.
@Reducer
public struct ReaderRelatedFeature {
    static let limit = 3

    public init() {}

    @ObservableState
    public struct State: Equatable {
        public let itemID: UUID
        public var articles = [RelatedArticle]()

        public init(itemID: UUID) {
            self.itemID = itemID
        }
    }

    public enum Action: Equatable {
        case appeared
        case loaded([RelatedArticle])
        /// Handled by the app reducer, which opens the article.
        case articleTapped(UUID)
    }

    @Dependency(\.stowerRepository)
    var repository

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .appeared:
                let related = repository.related
                return .run { [itemID = state.itemID] send in
                    // An extra: without it the article ends where it ends.
                    guard let articles = try? await related.articles(itemID, Self.limit) else { return }
                    await send(.loaded(articles))
                }

            case .loaded(let articles):
                state.articles = articles
                return .none

            case .articleTapped:
                return .none
            }
        }
    }
}
