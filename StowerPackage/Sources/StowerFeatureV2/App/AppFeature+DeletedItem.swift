import ComposableArchitecture
import Foundation
import StowerData

// Deleting the open article from the reader, and taking it back.
extension AppFeature {
    /// Leaves the reader for the list, and offers Undo for a moment.
    func closeDeletedArticle(state: inout State) -> EffectOf<Self> {
        guard let reader = state.reader else { return .none }
        let deleted = DeletedItemNotice(reader)
        state.reader = nil
        state.isReaderFocused = false
        state.library.openItemID = nil
        return offerUndo(of: deleted, state: &state)
    }

    /// Finishes a delete whose reader closed before it was done: with a swipe
    /// back, say, or because another article opened. Closing the reader
    /// cancels its work, and with it the delete or the offer to undo it.
    func finishDelete(_ deleted: DeletedItemNotice?, state: State) -> EffectOf<Self> {
        guard let deleted,
              state.reader?.itemID != deleted.itemID,
              state.recentlyDeletedItem?.itemID != deleted.itemID
        else { return .none }
        let repository = self.repository
        return .run { send in
            do {
                // Harmless when the first one was written after all.
                try await repository.deleteItem(deleted.itemID)
                await send(.closedArticleDeleted(deleted))
            } catch {
                await send(.library(.deleteFailed(error.localizedDescription)))
            }
        }
    }

    func offerUndo(of deleted: DeletedItemNotice, state: inout State) -> EffectOf<Self> {
        state.recentlyDeletedItem = deleted
        // "Still saved in Library" is no longer true of it.
        if state.recentlyCompletedItem?.id == deleted.itemID {
            state.recentlyCompletedItem = nil
        }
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

extension DeletedItemNotice {
    init(_ reader: ReaderFeature.State) {
        itemID = reader.itemID
        title = reader.item?.title ?? "Article"
    }
}

extension AppFeature.State {
    /// The open article, while a delete asked for in the reader is under way.
    var articleBeingDeleted: DeletedItemNotice? {
        guard let reader, reader.organize.isDeleting else { return nil }
        return DeletedItemNotice(reader)
    }
}
