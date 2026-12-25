import ComposableArchitecture
import Foundation
import StowerData

extension ReaderFeature {
    /// Follows the open article's row, so that one opened while it was still
    /// being saved turns into its finished capture in front of the reader.
    func contentStatusEffect(itemID: UUID) -> EffectOf<Self> {
        let repository = self.repository
        let clock = self.continuousClock
        return .run { send in
            while true {
                do {
                    for try await status in repository.contentStatusUpdates(itemID) {
                        await send(.contentStatusChanged(status))
                    }
                    return
                } catch where error.isDatabaseSuspension {
                    // The app is in the background; take it up again after.
                    try await clock.sleep(for: .seconds(1))
                }
            }
        }
        .cancellable(id: CancelID.contentStatus, cancelInFlight: true)
    }

    /// Loads what a save produced once it has been quiet for a moment:
    /// the document and the offline copy are recorded one after the other,
    /// and the page should only be replaced once.
    func loadFinishedCapture(itemID: UUID) -> EffectOf<Self> {
        let repository = self.repository
        let clock = self.continuousClock
        return .run { send in
            try await clock.sleep(for: .seconds(1))
            guard let item = try await repository.loadItem(itemID) else { return }
            async let document = repository.loadReaderDocument(itemID)
            async let sourceHTML = repository.loadSourceHTML(itemID)
            try await send(.finishedCaptureLoaded(item, document, sourceHTML))
        } catch: { error, _ in
            // The text on screen stays; it is replaced on the next opening.
            guard !error.isDatabaseSuspension else { return }
            reportIssue(error)
        }
        .cancellable(id: CancelID.finishedCapture, cancelInFlight: true)
    }
}
