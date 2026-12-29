import ComposableArchitecture
import Foundation
import SQLiteData
import StowerData

/// Child feature of the reader that stars, tags, and deletes the open
/// article, so it can be dealt with where it is read.
@Reducer
public struct ReaderOrganizeFeature {
    public init() {}

    @ObservableState
    public struct State: Equatable {
        public let itemID: UUID
        /// Database-observed, so a change made in the list, by a menu command
        /// or on another device shows here too.
        @Fetch var organization = ItemOrganizationRequest.Value()
        /// From the tap on Delete until the article is deleted or that fails.
        var isDeleting = false
        /// Non-nil while the New Tag sheet is up.
        var newTag: NewTag?
        @Presents var alert: AlertState<Action.Alert>?

        var filing: ItemFiling? { organization.filing }
        var tags: [Tag] { organization.tags }

        public init(itemID: UUID) {
            self.itemID = itemID
        }
    }

    public struct NewTag: Equatable, Sendable {
        var name = ""
        var colorHex: String
    }

    public enum Action: Equatable {
        case task
        case failed(String)
        case starButtonTapped
        case tagTapped(UUID)
        case newTagButtonTapped
        case newTagNameChanged(String)
        case newTagColorChanged(String)
        case newTagCreateButtonTapped
        case newTagDismissed
        case deleteButtonTapped
        case restoreButtonTapped
        case alert(PresentationAction<Alert>)
        case delegate(Delegate)

        public enum Alert: Equatable, Sendable {}

        public enum Delegate: Equatable, Sendable {
            /// The article is in Recently Deleted; there is nothing left to read.
            case deleted
        }
    }

    enum CancelID { case load }

    @Dependency(\.stowerRepository)
    var repository

    public var body: some ReducerOf<Self> {
        Reduce { state, action in
            let itemID = state.itemID
            let repository = self.repository

            switch action {
            case .task:
                let organization = state.$organization
                return .run { send in
                    do {
                        try await organization.load(ItemOrganizationRequest(itemID: itemID))
                    } catch {
                        // Backgrounded as it opened: not worth an alert.
                        guard !error.isDatabaseSuspension else { return }
                        await send(.failed(error.localizedDescription))
                    }
                }
                .cancellable(id: CancelID.load, cancelInFlight: true)

            case .failed(let message):
                state.isDeleting = false
                state.alert = AlertState {
                    TextState("Couldn’t Update Article")
                } actions: {
                    ButtonState(role: .cancel) { TextState("OK") }
                } message: {
                    TextState(message)
                }
                return .none

            case .starButtonTapped:
                guard let filing = state.filing else { return .none }
                return write { try await repository.setStarred(itemID, !filing.isStarred) }

            case .tagTapped(let tagID):
                guard let filing = state.filing else { return .none }
                return write {
                    if filing.tagIDs.contains(tagID) {
                        try await repository.removeTag(itemID, tagID)
                    } else {
                        try await repository.addTag(itemID, tagID)
                    }
                }

            case .newTagButtonTapped:
                state.newTag = NewTag(
                    colorHex: TagColorSuggester.suggestColor(
                        existingHexValues: state.tags.compactMap(\.colorHex)
                    )
                )
                return .none

            case .newTagNameChanged(let name):
                state.newTag?.name = name
                return .none

            case .newTagColorChanged(let colorHex):
                state.newTag?.colorHex = colorHex
                return .none

            case .newTagCreateButtonTapped:
                guard let newTag = state.newTag else { return .none }
                let name = newTag.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return .none }
                state.newTag = nil
                return write {
                    let tag = try await repository.createTag(name, newTag.colorHex.isEmpty ? nil : newTag.colorHex)
                    try await repository.addTag(itemID, tag.id)
                }

            case .newTagDismissed:
                state.newTag = nil
                return .none

            case .deleteButtonTapped:
                state.isDeleting = true
                return .run { send in
                    do {
                        try await repository.deleteItem(itemID)
                        await send(.delegate(.deleted))
                    } catch {
                        await send(.failed(error.localizedDescription))
                    }
                }

            case .restoreButtonTapped:
                return write { try await repository.restoreFromTrash(itemID) }

            case .delegate(.deleted):
                state.isDeleting = false
                return .none

            case .alert:
                return .none
            }
        }
        .ifLet(\.$alert, action: \.alert)
    }

    /// Observation shows the result; only a failure needs saying.
    private func write(_ operation: @escaping @Sendable () async throws -> Void) -> EffectOf<Self> {
        .run { send in
            do {
                try await operation()
            } catch {
                await send(.failed(error.localizedDescription))
            }
        }
    }
}
