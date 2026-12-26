import ComposableArchitecture
import Foundation
import StowerData

// Deleting the open article from the reader, and taking it back.
extension AppFeature {
    /// Leaves the reader for the list, and offers Undo for a moment.
    func closeDeletedArticle(state: inout State) -> EffectOf<Self> {
        guard let reader = state.reader else { return .none }
        let deleted = DeletedItemNotice(itemID: reader.itemID, title: reader.item?.title ?? "Article")
        state.recentlyDeletedItem = deleted
        // "Still saved in Library" is no longer true of it.
        if state.recentlyCompletedItem?.id == deleted.itemID {
            state.recentlyCompletedItem = nil
        }
        state.reader = nil
        state.isReaderFocused = false
        state.library.openItemID = nil
        let clock = self.clock
        return .run { send in
            try await clock.sleep(for: .seconds(6))
            await send(.deletedItemNoticeExpired(deleted.itemID))
        }
        .cancellable(id: CancelID.deletedItemNotice, cancelInFlight: true)
    }

    func undoDelete(state: inout State) -> EffectOf<Self> {
        guard let deleted = state.recentlyDeletedItem else { return .none }
        state.recentlyDeletedItem = nil
        let repository = self.repository
        return .merge(
            .cancel(id: CancelID.deletedItemNotice),
            .run { send in
                do {
                    try await repository.restoreFromTrash(deleted.itemID)
                } catch {
                    await send(.library(.deleteFailed(error.localizedDescription)))
                }
            }
        )
    }
}

/// An article just deleted from the reader, while Undo is offered for it.
public struct DeletedItemNotice: Equatable, Sendable {
    public var itemID: UUID
    public var title: String
}
