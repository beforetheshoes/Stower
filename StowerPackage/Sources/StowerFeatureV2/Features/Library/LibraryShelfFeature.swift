import ComposableArchitecture
import Foundation
import SQLiteData
import StowerData

/// "From your Library": a few older saves above the Inbox, chosen once a day.
@Reducer
public struct LibraryShelfFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        @Shared(.showsLibraryShelf)
        var isEnabled
        @Fetch var articles = [ShelfArticle]()

        public init() {}
    }

    public enum Action: Equatable {
        /// The app opened or came back, maybe on a new day.
        case dayMayHaveChanged
        /// Handled by the app reducer, which opens the article.
        case articleTapped(UUID)
        case notInterestedTapped(UUID)
        /// Cancels choosing: see `AppFeature`'s `sceneDidEnterBackground`.
        case sceneDidEnterBackground
    }

    private enum CancelID {
        case prepare
    }

    @Dependency(\.calendar)
    var calendar
    @Dependency(\.date)
    var date
    @Dependency(\.stowerRepository)
    var repository

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .dayMayHaveChanged:
                guard state.isEnabled else { return .none }
                let day = LibraryShelfDay(date.now, calendar: calendar)
                let related = repository.related
                let articles = state.$articles
                return .run { _ in
                    try await related.prepareShelf(day)
                    try await articles.load(LibraryShelfRequest(dayKey: day.key), animation: .default)
                } catch: { error, _ in
                    // Coming back to the app tries again.
                    guard !error.isDatabaseSuspension else { return }
                    reportIssue(error)
                }
                .cancellable(id: CancelID.prepare, cancelInFlight: true)

            case .articleTapped:
                return .none

            case .notInterestedTapped(let id):
                let related = repository.related
                return .run { _ in
                    await reportingErrors { try await related.dismissFromShelf(id) }
                }

            case .sceneDidEnterBackground:
                return .cancel(id: CancelID.prepare)
            }
        }
    }
}

extension SharedKey where Self == AppStorageKey<Bool>.Default {
    /// Kept on this device, like the other view options.
    static var showsLibraryShelf: Self {
        Self[.appStorage("showsLibraryShelf"), default: true]
    }
}
