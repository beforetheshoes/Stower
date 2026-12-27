import ComposableArchitecture
import StowerData
import SwiftUI

/// Star, tag and delete, for the reader's More menu and the Mac's toolbar.
struct ReaderOrganizeControls: View {
    let store: StoreOf<ReaderOrganizeFeature>

    var body: some View {
        let filing = store.filing
        if filing?.isInTrash == true {
            Button("Restore", systemImage: "arrow.uturn.backward") {
                store.send(.restoreButtonTapped)
            }
            .help("Move out of Recently Deleted")
        } else {
            let isStarred = filing?.isStarred == true
            Button(isStarred ? "Unstar" : "Star", systemImage: isStarred ? "star.fill" : "star") {
                store.send(.starButtonTapped)
            }
            .help(isStarred ? "Remove the star from this article" : "Star this article")
            .disabled(filing == nil)

            Menu("Tags", systemImage: filing?.tagIDs.isEmpty == false ? "tag.fill" : "tag") {
                ForEach(store.tags) { tag in
                    Toggle(
                        tag.name,
                        isOn: Binding(
                            get: { filing?.tagIDs.contains(tag.id) == true },
                            set: { _ in store.send(.tagTapped(tag.id)) }
                        )
                    )
                }
                Divider()
                Button("New Tag…", systemImage: "plus") {
                    store.send(.newTagButtonTapped)
                }
            }
            .help("Tag this article")
            .disabled(filing == nil)

            Button("Delete", systemImage: "trash", role: .destructive) {
                store.send(.deleteButtonTapped)
            }
            .help("Move to Recently Deleted")
            .disabled(filing == nil)
        }
    }
}

extension View {
    /// The sheet and alert the controls bring up. Attached to the reader
    /// itself: a menu is gone by the time either would be shown.
    func readerOrganizePresentations(
        _ store: StoreOf<ReaderOrganizeFeature>,
        palette: FlexokiPalette
    ) -> some View {
        modifier(ReaderOrganizePresentations(store: store, palette: palette))
    }
}

private struct ReaderOrganizePresentations: ViewModifier {
    @Bindable var store: StoreOf<ReaderOrganizeFeature>
    let palette: FlexokiPalette

    func body(content: Content) -> some View {
        content
            .task(id: store.itemID) { store.send(.task) }
            .alert($store.scope(state: \.alert, action: \.alert))
            .sheet(
                isPresented: Binding(
                    get: { store.newTag != nil },
                    set: { if !$0 { store.send(.newTagDismissed) } }
                )
            ) {
                NewTagSheet(
                    name: Binding(
                        get: { store.newTag?.name ?? "" },
                        set: { store.send(.newTagNameChanged($0)) }
                    ),
                    colorHex: Binding(
                        get: { store.newTag?.colorHex ?? "" },
                        set: { store.send(.newTagColorChanged($0)) }
                    ),
                    palette: palette,
                    onCancel: { store.send(.newTagDismissed) },
                    onCreate: { store.send(.newTagCreateButtonTapped) }
                )
            }
    }
}
