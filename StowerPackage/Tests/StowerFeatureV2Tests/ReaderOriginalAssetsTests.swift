import ComposableArchitecture
import Foundation
@testable import StowerData
@testable import StowerFeature
import Testing

/// An article saved with a copy of its page has everything Original View
/// shows, so nothing is fetched for it again.
@MainActor
struct ReaderOriginalAssetsTests {
    /// What the page's site is asked for when the reader shows the original.
    private func requests(captureVersion: Int, itemID: Int) async throws -> [String] {
        let site = try LocalSite(["/ads.js": LocalSite.Page(body: "1")])
        defer { site.stop() }
        let url = try await site.start().appending(path: "post")
        let item = SavedItem(
            title: "A Post",
            content: "",
            id: UUID(itemID),
            sourceURL: url.absoluteString,
            captureVersion: captureVersion
        )
        var state = ReaderFeature.State(item: item)
        state.sourceHTML = "<html><body><p>Text</p><script src=\"/ads.js\"></script></body></html>"
        let store = TestStore(initialState: state) {
            ReaderFeature()
        } withDependencies: {
            $0.readerDisplayPreferenceClient.save = { _, _ in }
        }
        store.exhaustivity = .off(showSkippedAssertions: false)

        await store.send(.switchRenderMode(.webView))
        await store.finish(timeout: .seconds(20))
        return site.requests.value
    }

    @Test
    func showingTheSavedPageFetchesNothing() async throws {
        #expect(try await requests(captureVersion: 1, itemID: 901).isEmpty)
    }

    /// Saved before Stower kept the page: its files are fetched once.
    @Test
    func anOlderArticleStillGetsItsFiles() async throws {
        #expect(try await requests(captureVersion: 0, itemID: 902) == ["GET /ads.js HTTP/1.1"])
    }
}
