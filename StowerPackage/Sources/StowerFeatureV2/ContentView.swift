import ComposableArchitecture
import SQLiteData
import StowerData
import SwiftUI

public struct ContentView: View {
    let store: StoreOf<AppFeature>
    @Environment(\.scenePhase)
    private var scenePhase
    @Dependency(\.defaultDatabase)
    private var database

    public init(store: StoreOf<AppFeature>) {
        self.store = store
    }

    public var body: some View {
        AppView(store: store)
            .task {
                #if os(iOS)
                // iOS also starts Stower in the background, and then
                // `scenePhase` is there from the beginning and does not
                // change until Stower is opened.
                if UIApplication.shared.applicationState == .background {
                    enterBackground()
                }
                #endif
                store.send(.onAppear)
            }
            .task {
                // After launch has settled, so it does not compete with it.
                try? await Task.sleep(for: .seconds(1))
                ReaderPagePool.shared.warm()
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .background:
                    // The database is in an App Group container, and iOS kills
                    // a process with 0xDEAD10CC if it still holds a lock on a
                    // shared file when suspended. Periodic CloudKit sync writes
                    // in the background, so this is not hypothetical — it is
                    // what took the shipped build down. Suspending here turns a
                    // termination into an interrupted write we can retry.
                    //
                    // Cancel the long-running database effects first: GRDB's
                    // suspension leaves WAL reads and deferred transactions
                    // running, and a startup scan mid-flight is exactly what a
                    // second TestFlight termination caught.
                    enterBackground()
                    ReaderPagePool.shared.drain()
                case .active:
                    DatabaseSuspensionObserver.resume()
                    // When the user returns to Stower after sharing a URL from
                    // Safari (or any other app), the share extension has
                    // already enqueued an ingestion job to the shared App Group
                    // database, but the main app has no other way to discover
                    // it. Re-drain the queue and reload the library whenever
                    // the scene becomes active.
                    store.send(.sceneDidBecomeActive)
                    ReaderPagePool.shared.warm()
                case .inactive:
                    break
                @unknown default:
                    break
                }
            }
    }

    private func enterBackground() {
        guard DatabaseSuspensionObserver.isSupported else { return }
        store.send(.sceneDidEnterBackground)
        DatabaseSuspensionObserver.suspend(database)
    }
}

/// Menu commands and their keyboard shortcuts. On iPadOS these are what a
/// hardware keyboard gets; the reader had no shortcuts there at all.
public struct ReaderCommands: Commands {
    let store: StoreOf<AppFeature>

    public init(store: StoreOf<AppFeature>) {
        self.store = store
    }

    public var body: some Commands {
        #if os(iOS)
        // The Mac gets this item, and its shortcut, from the Settings scene.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                store.send(.openSettings)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
        #endif
        CommandGroup(replacing: .newItem) {
            Button("New Link…") {
                store.send(.library(.newURLCommand))
            }
            .keyboardShortcut("n", modifiers: .command)
        }
        CommandMenu("Reader") {
            #if os(iOS)
            let focusTitle = store.isReaderFocused ? "Exit Full Screen" : "Full Screen"
            #else
            // The window has a Full Screen command of its own on the Mac.
            let focusTitle = store.isReaderFocused ? "Exit Reader Focus" : "Focus Reader"
            #endif
            Button(focusTitle) {
                store.send(.readerFocusButtonTapped)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!store.canFocusReader)

            Divider()

            Button("Previous Article") {
                store.send(.previousArticleButtonTapped)
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!store.canNavigateToPreviousArticle)

            Button("Next Article") {
                store.send(.nextArticleButtonTapped)
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!store.canNavigateToNextArticle)

            Divider()

            Button("Toggle Read") {
                store.send(.toggleSelectedItemRead)
            }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(!store.canFocusReader)

            Button("Toggle Star") {
                store.send(.toggleSelectedItemStarred)
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!store.canFocusReader)

            Divider()

            Button("Export as EPUB…") {
                store.send(.exportOpenArticleAsEPUB)
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!store.canExportOpenArticleAsEPUB)
        }
    }
}

#if os(macOS)
/// The contents of the Mac's Settings window.
public struct SettingsWindow: View {
    let store: StoreOf<AppFeature>

    public init(store: StoreOf<AppFeature>) {
        self.store = store
    }

    public var body: some View {
        let palette = store.palette
        NavigationStack {
            SettingsScreen(store: store.scope(state: \.settings, action: \.settings))
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 480, idealHeight: 640)
        .tint(palette.primary)
        .environment(\.flexokiPalette, palette)
        .preferredColorScheme(palette.colorScheme)
    }
}
#endif

public struct AppView: View {
    @Bindable var store: StoreOf<AppFeature>
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var previousColumnVisibility: NavigationSplitViewVisibility = .all
    @State private var readerSession = ReaderWebSession()
    #if os(macOS)
    @Environment(\.openSettings)
    private var openSettingsWindow
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass)
    private var horizontalSizeClass
    #endif

    public init(store: StoreOf<AppFeature>) {
        self.store = store
    }

    public var body: some View {
        let palette = store.palette

        navigationContainer(palette: palette)
            // No custom toolbar background — Liquid Glass renders the
            // window chrome automatically on iOS 26 / macOS 26. The
            // `.tint(palette.primary)` below is how Flexoki branding
            // still propagates into the glass bar.
            .tint(palette.primary)
            .preferredColorScheme(palette.colorScheme)
            .environment(\.flexokiPalette, palette)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    // It would cover the controls for what is being read, and
                    // nothing in it is lost by waiting until they are gone.
                    if !store.failedImports.isEmpty, readerSession.listenBarHeight == 0 {
                        importFailureNotice(imports: store.failedImports, palette: palette)
                    }
                    if let message = store.startupErrorMessage {
                        startupFailureNotice(message: message, palette: palette)
                    }
                }
            }
            // Transient notices float over the content instead of insetting
            // it, so a six-second banner never shoves the list up and back.
            .overlay(alignment: .bottom) {
                VStack(spacing: 8) {
                    // The list shows a row for each save in progress. The
                    // notice is for the lists a new save does not land in.
                    if store.pendingSaveCount > 0, !store.library.showsPendingSaves {
                        savingNotice(count: store.pendingSaveCount, palette: palette)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    #if os(iOS)
                    // The Mac composer row shows this itself.
                    if store.library.isImportingFile {
                        progressNotice("Importing…")
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    #endif
                    if let completedItem = store.recentlyCompletedItem {
                        completedItemNotice(completedItem, palette: palette)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if let deletedItem = store.recentlyDeletedItem {
                        deletedItemNotice(deletedItem, palette: palette)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                .padding(.bottom, 8 + readerSession.listenBarHeight)
                .animation(.snappy(duration: 0.3), value: store.pendingSaveCount)
                .animation(.snappy(duration: 0.3), value: store.library.isImportingFile)
                .animation(.snappy(duration: 0.3), value: store.recentlyCompletedItem?.id)
                .animation(.snappy(duration: 0.3), value: store.recentlyDeletedItem)
            }
            .onChange(of: store.reader?.itemID) { _, itemID in
                if itemID == nil {
                    readerSession.reset()
                }
            }
            .alert($store.scope(state: \.sync.resetAlert, action: \.sync.resetAlert))
            #if os(iOS)
            // Full screen hides the columns, and only the regular-width layout
            // has a control to leave it. A window that goes compact in full
            // screen would come back with the columns shown and full screen
            // still on, with no way out. Watched here, at the root: the split
            // view itself is gone by the time the size class is compact.
            .onChange(of: horizontalSizeClass) { _, sizeClass in
                if sizeClass == .compact, store.isReaderFocused {
                    store.send(.exitReaderFocus)
                }
            }
            #endif
            // Lives at the root rather than on `LibraryScreen` because Mac
            // reader focus removes the library from the hierarchy, and the
            // export command must still be able to present its save panel.
            .modifier(EPUBExportPresenter(store: store.scope(state: \.library, action: \.library)))
            .sheet(item: $store.scope(\.$siteVerification, action: \.siteVerification)) { verificationStore in
                NavigationStack {
                    SiteVerificationScreen(store: verificationStore)
                }
                .tint(palette.primary)
                .environment(\.flexokiPalette, palette)
                .preferredColorScheme(palette.colorScheme)
            }
            .sheet(isPresented: $store.isSettingsPresented.sending(\.settingsPresentationChanged)) {
                NavigationStack {
                    SettingsScreen(store: store.scope(\.settings, action: \.settings))
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { store.send(.closeSettings) }
                            }
                        }
                }
                .tint(palette.primary)
                .environment(\.flexokiPalette, palette)
                .preferredColorScheme(palette.colorScheme)
            }
    }

    private func importFailureNotice(
        imports: [FailedImport],
        palette: FlexokiPalette
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90")
                .foregroundStyle(palette.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    imports.count == 1
                        ? "1 import needs attention."
                        : "\(imports.count) imports need attention."
                )
                .font(.callout.weight(.medium))

                // Name the first failure outright. Knowing which link failed
                // and why is what makes Retry a decision instead of a guess.
                if let first = imports.first {
                    Text(first.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let reason = first.reason {
                        Text(reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if imports.count > 1 {
                        Text(
                            imports.count == 2
                                ? "and 1 more"
                                : "and \(imports.count - 1) more"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8)
            // The banner stays deliberately bounded — one failure, truncated.
            // Copy is the escape hatch that yields all of them in full.
            CopyButton(
                text: FailedImport.diagnosticReport(from: imports),
                style: .compact
            )
            Button("Dismiss") {
                store.send(.ingestion(.dismissFailedImportsTapped))
            }
            Button("Retry") {
                store.send(.ingestion(.retryFailedImportsTapped))
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    /// Startup failures were previously invisible: `startupErrorMessage` was
    /// set on `.startupFailed` and read by no view, while `startupFinished`
    /// was also set — so a failed bootstrap presented a fully navigable app
    /// with a silently empty library and no indication anything was wrong.
    private func startupFailureNotice(
        message: String,
        palette: FlexokiPalette
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.error)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Stower didn't finish starting up.")
                    .font(.callout.weight(.medium))
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 8)
            CopyButton(text: message, style: .compact)
            Button("Dismiss") {
                store.send(.dismissStartupErrorTapped)
            }
            Button("Retry") {
                store.send(.onAppear)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func savingNotice(count: Int, palette: FlexokiPalette) -> some View {
        progressNotice(count == 1 ? "Saving article…" : "Saving \(count) articles…")
    }

    private func progressNotice(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            Text(text)
                .font(.callout.weight(.medium))
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private func completedItemNotice(
        _ item: SavedItem,
        palette: FlexokiPalette
    ) -> some View {
        undoNotice(
            title: "Done",
            detail: "Still saved in Library",
            systemImage: "checkmark.circle.fill",
            color: palette.success,
            accessibilityLabel: "Done. \(item.title) is still saved in Library."
        ) { store.send(.undoCompletedItemTapped) }
    }

    private func deletedItemNotice(
        _ item: DeletedItemNotice,
        palette: FlexokiPalette
    ) -> some View {
        undoNotice(
            title: "Deleted",
            detail: "Moved to Recently Deleted",
            systemImage: "trash.circle.fill",
            color: palette.error,
            accessibilityLabel: "Deleted. \(item.title) is in Recently Deleted."
        ) { store.send(.undoDeletedItemTapped) }
    }

    private func undoNotice(
        title: LocalizedStringKey,
        detail: LocalizedStringKey,
        systemImage: String,
        color: Color,
        accessibilityLabel: String,
        onUndo: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout)
                    .bold()
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Button("Undo", action: onUndo)
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAction(named: "Undo", onUndo)
    }

    @ViewBuilder
    private func navigationContainer(palette: FlexokiPalette) -> some View {
        #if os(macOS)
        if store.isReaderFocused,
           let readerStore = store.scope(\.reader, action: \.reader.presented) {
            readerSurface(
                readerStore,
                palette: palette,
                isFocused: true
            )
        } else {
            splitNavigationView(palette: palette)
        }
        #else
        #if os(iOS)
        // On iPhone (compact), NavigationSplitView's detail column does not
        // reliably push when an `if let` swap toggles its content — taps on
        // library rows mutate `state.reader` but the screen never advances.
        // Use a single NavigationStack with the library as the root and the
        // reader as a binding-driven `.navigationDestination`, which pushes
        // and pops correctly and auto-clears `state.reader` on pop.
        if horizontalSizeClass == .compact {
            NavigationStack {
                LibraryScreen(
                    store: store.scope(\.library, action: \.library),
                    onOpenSettings: { store.send(.openSettings) },
                    onOpenFilters: { store.send(.filterSheetPresentationChanged(true)) }
                )
                    .scrollContentBackground(.hidden)
                    .background(palette.bg)
                    .navigationDestination(
                        item: $store.scope(\.$reader, action: \.reader)
                    ) { readerStore in
                        // One session for as long as the article is open. This
                        // runs again whenever the library changes, and a new
                        // session would close the controls that are showing.
                        ReaderScreen(store: readerStore, session: readerSession)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(palette.bg)
                    }
            }
            .sheet(isPresented: $store.isFilterSheetPresented.sending(\.filterSheetPresentationChanged)) {
                filterSheet(palette: palette)
            }
        } else {
            splitNavigationView(palette: palette)
        }
        #else
        splitNavigationView(palette: palette)
        #endif
        #endif
    }

    #if os(iOS)
    /// Modal sidebar presented from the iPhone library toolbar. Reuses the
    /// shared `SidebarScreen`, but rows are wired to dismiss the sheet via
    /// the `onSelect` closure rather than push a NavigationSplitView column.
    @ViewBuilder
    private func filterSheet(palette: FlexokiPalette) -> some View {
        NavigationStack {
            SidebarScreen(
                store: store.scope(\.sidebar, action: \.sidebar),
                onOpenSettings: { store.send(.openSettings) },
                // The reducer closes the sheet when a list is chosen.
                onSelect: { _ in }
            )
            .scrollContentBackground(.hidden)
            .background(palette.bg2)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { store.send(.filterSheetPresentationChanged(false)) }
                }
            }
        }
        .tint(palette.primary)
        .environment(\.flexokiPalette, palette)
        .preferredColorScheme(palette.colorScheme)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #endif

    @ViewBuilder
    private func splitNavigationView(palette: FlexokiPalette) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarScreen(
                store: store.scope(\.sidebar, action: \.sidebar)
            ) {
                #if os(macOS)
                openSettingsWindow()
                #else
                store.send(.openSettings)
                #endif
            }
            .scrollContentBackground(.hidden)
            .background(palette.bg2)
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 320)
        } content: {
            LibraryScreen(
                store: store.scope(\.library, action: \.library),
                usesSelection: true
            )
                .scrollContentBackground(.hidden)
                .background(palette.bg2)
                .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 500)
        } detail: {
            // `ContentUnavailableView` is self-sizing, so `.background()`
            // alone only paints the card-sized area around its content —
            // leaving the rest of the detail column painted in the system
            // `windowBackgroundColor` (white in light mode). We have to
            // explicitly expand the content to fill the column *before*
            // applying the background so the fill paints the entire pane.
            #if os(macOS)
            if let readerStore = store.scope(\.reader, action: \.reader.presented) {
                readerSurface(
                    readerStore,
                    palette: palette,
                    isFocused: false
                )
            } else {
                ContentUnavailableView(
                    "Select an Item",
                    systemImage: "doc.text",
                    description: Text("Choose an article from Library to read.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.bg)
            }
            #else
            if let readerStore = store.scope(\.reader, action: \.reader.presented) {
                NavigationStack {
                    ReaderScreen(
                        store: readerStore,
                        session: readerSession,
                        isReaderFocused: store.isReaderFocused
                    ) { store.send(.readerFocusButtonTapped) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.bg)
            } else {
                ContentUnavailableView(
                    "Select an Item",
                    systemImage: "doc.text",
                    description: Text("Choose an article from Library to read.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.bg)
            }
            #endif
        }
        #if os(iOS)
        .onChange(of: store.isReaderFocused) { _, isFocused in
            if isFocused {
                previousColumnVisibility = columnVisibility
                columnVisibility = .detailOnly
            } else if columnVisibility == .detailOnly {
                columnVisibility = previousColumnVisibility
            }
        }
        // The system's sidebar button brings the columns back by itself. Full
        // screen has ended then too, and the columns stay as it set them.
        .onChange(of: columnVisibility) { _, visibility in
            if store.isReaderFocused, visibility != .detailOnly {
                store.send(.exitReaderFocus)
            }
        }
        #endif
    }

    #if os(macOS)
    private func readerSurface(
        _ readerStore: StoreOf<ReaderFeature>,
        palette: FlexokiPalette,
        isFocused: Bool
    ) -> some View {
        NavigationStack {
            ReaderScreen(
                store: readerStore,
                session: readerSession,
                isReaderFocused: isFocused
            ) { store.send(.readerFocusButtonTapped) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.bg)
    }
    #endif
}
