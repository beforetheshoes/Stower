import ComposableArchitecture
import Foundation
import StowerData

/// Shows a site's "are you human" check to the user, and saves the article
/// from the same page as soon as the site lets them in.
@Reducer
public struct SiteVerificationFeature {
    public init() {}

    /// What the page is being opened for.
    public enum Target: Equatable, Sendable {
        /// A save set aside in the queue.
        case queuedSave(UUID)
        /// A refresh of an article that is in the library.
        case article(UUID)
    }

    @ObservableState
    public struct State: Equatable {
        public enum Phase: Equatable, Sendable {
            case checking
            case saving
            case failed(String)
        }

        public let url: URL
        public let target: Target
        public var phase = Phase.checking
        /// The site turned the page away, with nothing on it to complete.
        public var isRefused = false
        /// Each attempt opens a page of its own: a capture leaves the last
        /// one holding the reader's copy of the article.
        public var attempt = 0

        public init(url: URL, target: Target) {
            self.url = url
            self.target = target
        }
    }

    public enum Action: Equatable {
        case cancelTapped
        case pageFailed(String)
        /// The site let the user in and the page is on screen.
        case pagePassed(SiteVerificationPage)
        case pageRefused
        case saveFailed(String)
        case saveFinished(SavedItem)
        case tryAgainTapped
        case delegate(Delegate)

        public enum Delegate: Equatable {
            case saved(SavedItem)
        }
    }

    @Dependency(\.articleSaveClient)
    var articleSaveClient
    @Dependency(\.date)
    var date
    @Dependency(\.dismiss)
    var dismiss
    @Dependency(\.stowerRepository)
    var repository

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case .cancelTapped:
                // The link stays in the list, or the article as it was.
                return .run { [dismiss] _ in await dismiss() }

            case .pageFailed(let message), .saveFailed(let message):
                state.phase = .failed(message)
                return .none

            case .pagePassed(let page):
                guard state.phase == .checking else { return .none }
                state.phase = .saving
                let articleSaveClient = self.articleSaveClient
                let repository = self.repository
                let date = self.date
                return .run { [url = state.url, target = state.target] send in
                    do {
                        // The usual save or refresh, reading the page that is
                        // already open instead of fetching it.
                        let item = try await withDependencies {
                            $0.urlIngestionClient = URLIngestionClient { url in
                                try await URLIngestionClient.articleOrVideo(from: url) { try await page.capture() }
                            }
                        } operation: {
                            switch target {
                            case .queuedSave(let jobID):
                                let result = try await QueuedSave.$jobID.withValue(jobID) {
                                    try await articleSaveClient.save(url)
                                }
                                try await repository.completeIngestionJob(jobID, date.now)
                                return result.item
                            case .article(let itemID):
                                return try await articleSaveClient.refresh(itemID, url).item
                            }
                        }
                        await send(.saveFinished(item))
                    } catch is CancellationError {
                        return
                    } catch {
                        await send(.saveFailed(error.localizedDescription))
                    }
                }

            case .pageRefused:
                state.isRefused = true
                return .none

            case .saveFinished(let item):
                return .send(.delegate(.saved(item)))

            case .tryAgainTapped:
                state.phase = .checking
                state.isRefused = false
                state.attempt += 1
                return .none

            case .delegate:
                return .none
            }
        }
    }
}
