import AppKit
import NaturalLanguage
import NookKit
import Observation
import SwiftUI
import Translation
import UniformTypeIdentifiers

struct ContentView: View {
    private static let sidebarVisibleKey = "sidebarVisible"

    @State private var store = ReaderStore.shared
    private let updateController = UpdateController.shared
    @State private var isAddingFeed = false
    @State private var isImportingOPML = false
    @State private var isExportingOPML = false
    @State private var opmlImport: OPMLImportRequest?
    @State private var imagePresenter = ArticleImagePresenter()
    @State private var columnVisibility: NavigationSplitViewVisibility
    @AppStorage("inspectorPresented") private var isInspectorPresented = true
    @AppStorage(ContentView.sidebarVisibleKey) private var sidebarVisible = true
    @AppStorage("autoRefreshEnabled") private var autoRefreshEnabled = true
    @AppStorage("refreshIntervalMinutes") private var refreshIntervalMinutes = 30
    @AppStorage("showUnreadBadge") private var showUnreadBadge = true
    @AppStorage(ReaderStore.translateTitlesPromoSeenKey) private var hasSeenTranslatePromo = false
    @AppStorage(ReaderStore.translateListTitlesKey) private var translateListTitles = false
    @AppStorage(PlusCredential.configuredKey) private var signedInToPlus = false
    @State private var showTranslatePromo = false
    @State private var plusStore = PlusStore()
    @State private var composeSession: ComposeSession?

    /// The sheet's identity and its payload must change as one value. Keeping
    /// `isPresented` and `composeTarget` in separate state let SwiftUI create the
    /// first sheet from the old `.newPost` target before the draft assignment was
    /// visible; reopening worked only because the target had settled by then.
    private struct ComposeSession: Identifiable {
        let id = UUID()
        let target: PlusComposeTarget
    }

    // In-app browser (window-wide bottom sheet).
    @State private var browserDragOffset: CGFloat = 0
    @AppStorage("readerLinkBehavior") private var readerLinkBehavior = ReaderLinkBehavior.inApp
    @AppStorage("readerFont") private var readerFont = ReaderFont.system
    @AppStorage("readerFontSize") private var readerFontSize = 18
    @AppStorage("readerLineHeight") private var readerLineHeight = 1.7
    @AppStorage("readerLetterSpacing") private var readerLetterSpacing = 0.0
    @AppStorage("readerBackgroundOption") private var readerBackgroundOption = ReaderColorOption.automatic
    @AppStorage("readerBackgroundHex") private var readerBackgroundHex = "#FFFFFF"
    @AppStorage("readerTextOption") private var readerTextOption = ReaderColorOption.automatic
    @AppStorage("readerTextHex") private var readerTextHex = "#1A1A1A"

    private var readerStyle: ReaderStyle {
        ReaderStyle(
            font: readerFont,
            fontSize: readerFontSize,
            lineHeight: readerLineHeight,
            letterSpacing: readerLetterSpacing,
            backgroundOption: readerBackgroundOption,
            backgroundHex: readerBackgroundHex,
            textOption: readerTextOption,
            textHex: readerTextHex
        )
    }

    init() {
        // Restore the last sidebar state before the first render to avoid a flash.
        let wasVisible = UserDefaults.standard.object(forKey: ContentView.sidebarVisibleKey) as? Bool ?? true
        _columnVisibility = State(initialValue: wasVisible ? .all : .doubleColumn)
    }

    /// Presents the one-time list-title-translation promo, at most once ever
    /// (marked seen immediately) and only when Apple Intelligence is available and
    /// the feature isn't already on.
    private func maybePresentTranslateTitlesPromo() {
        guard !hasSeenTranslatePromo,
              !translateListTitles,
              NaturalTranslator.isAvailable(for: TranslationSettings.titleProvider()) else { return }
        hasSeenTranslatePromo = true
        showTranslatePromo = true
    }

    var body: some View {
        #if DEBUG || NOOK_PERFORMANCE_TRACE
        let _ = MainThreadLog.add("root.body", ms: 0)
        #endif
        // Applied outside `workspace`: one more modifier on that chain is past
        // what the type checker resolves in reasonable time.
        workspace
            .background { ReaderCommandActionsPublisher(store: store, isEnabled: composeSession == nil) }
    }

    private var workspace: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            FeedSidebar(
                store: store,
                updateController: updateController,
                onChooseSyncFolder: { chooseSyncFolder() },
                onAddFeed: { isAddingFeed = true },
                onImportOPML: { isImportingOPML = true },
                onExportOPML: { isExportingOPML = true },
                drafts: signedInToPlus ? plusStore.drafts : [],
                onOpenDraft: { presentComposer(.draft($0)) }
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 340)
        } content: {
            ArticleListView(store: store, onAddFeed: { isAddingFeed = true })
                .navigationSplitViewColumnWidth(min: 340, ideal: 420, max: 540)
        } detail: {
            ReaderWorkspaceView(store: store, isInspectorPresented: $isInspectorPresented)
        }
        .articleImageOverlay(imagePresenter)
        .frame(minWidth: 920, minHeight: 640)
        // OPML import progress: feeds and folders land at once (Phase 1); this
        // thin banner tracks the content fetch and reserves zero height when idle.
        .safeAreaInset(edge: .top, spacing: 0) { ImportProgressBanner(store: store) }
        .background(ClassicAppearanceReaderObserver())
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                // Add Feed, New Folder, and OPML import/export live in the
                // sidebar's bottom bar (the native place for library-management
                // actions); the toolbar keeps only the global Refresh.
                Button {
                    store.refreshAll()
                } label: {
                    // Swap the icon for a spinner while any refresh (including an
                    // automatic one) runs, so the disabled button reads as "busy"
                    // rather than broken.
                    if store.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Refresh All", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(store.feeds.isEmpty || store.isRefreshing)
                .help(store.isRefreshing ? "Refreshing…" : "Refresh All Feeds")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if signedInToPlus {
                    Button {
                        presentComposer(.newPost)
                    } label: {
                        Label("Write a post", systemImage: "square.and.pencil")
                            .labelStyle(.titleAndIcon)
                            .fontWeight(.semibold)
                            .padding(.horizontal, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PlusTheme.accent.opacity(0.14))
                    .help("Write a post")
                    .accessibilityIdentifier("plus-compose-button")
                }

                // The root body must not read the selected article: every keyboard
                // move would re-run it, and with it the sidebar and list columns.
                // Leaf views own those reads and resolve missing IDs themselves.
                SelectedStarToolbarButton(store: store)
                    .help("Star Article")

                SelectedMarkReadToolbarButton(store: store)
                    .help("Mark Selected Article as Read")

                SelectedShareToolbarMenu(store: store)
                    .help("Share Article")

                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Toggle Inspector")
            }

            ToolbarItem(placement: .principal) {
                WindowBreadcrumbToolbarHost(store: store)
            }
        }
        .sheet(isPresented: $isAddingFeed) {
            AddFeedSheet(folders: store.feedFolders) { feedURL, folder in
                try await store.addFeed(urlString: feedURL, toFolder: folder)
            }
        }
        .sheet(item: $composeSession) { session in
            PlusComposeView(store: plusStore, target: session.target) {
                composeSession = nil
            }
        }
        // One-time promo introducing list-title translation (shown once per app).
        .sheet(isPresented: $showTranslatePromo) {
            TranslateTitlesPromoView(
                onEnable: {
                    translateListTitles = true
                    showTranslatePromo = false
                },
                onNotNow: { showTranslatePromo = false }
            )
            .frame(width: 420)
        }
        .fileImporter(
            isPresented: $isImportingOPML,
            allowedContentTypes: [.opml, .xml],
            allowsMultipleSelection: false
        ) { result in
            guard case .success(let urls) = result, let fileURL = urls.first else { return }
            let candidates = store.parseOPML(at: fileURL)
            if candidates.isEmpty {
                store.errorMessage = String(localized: "No feeds found in the OPML file.")
            } else {
                opmlImport = OPMLImportRequest(feeds: candidates)
            }
        }
        .sheet(item: $opmlImport) { request in
            OPMLImportView(
                feeds: request.feeds,
                existingKeys: Set(store.feeds.flatMap { [$0.feedURL.feedIdentityKey, $0.siteURL.feedIdentityKey] })
            ) { selected in
                store.importFeeds(selected)
            }
        }
        .fileExporter(
            isPresented: $isExportingOPML,
            document: OPMLDocument(feeds: store.exportableFeeds),
            contentType: .opml,
            defaultFilename: "NookSubscriptions.opml"
        ) { result in
            store.handleOPMLExport(result)
        }
        .task {
            if signedInToPlus {
                plusStore.loadDrafts()
                // Restore the publication independently of the reader bootstrap.
                // Existing writers who signed in before My Nook was introduced may
                // not have its URL mirrored into defaults yet; loading Plus content
                // once makes the sidebar entry appear without delaying local feeds.
                Task { await plusStore.loadContent() }
            }
            // The store computes the unread count; macOS reflects it on the Dock.
            store.onUnreadBadgeChange = { count in
                NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
            }
            // Mirror the badge preference into the store before loading, so the
            // first badge update (driven by the store) already respects it.
            store.showsUnreadBadge = showUnreadBadge
            await store.bootstrap()
            #if DEBUG
            await PerfDriver.shared.runIfRequested(store: store)
            #endif
            // Let the window paint the loaded library first, then kick off the
            // launch-time bursts (WebKit warm-up and the network refresh) so
            // their CPU/IO spike doesn't stall the first frames.
            try? await Task.sleep(for: .milliseconds(600))
            // Warm up WebKit so the first in-app browser opens without the
            // ~2-3s cold-start delay.
            WebViewWarmer.warmUp()
            // Sync on launch so the reader opens on fresh articles.
            if autoRefreshEnabled { store.refreshOnActivation(honorThrottle: true) }
            maybePresentTranslateTitlesPromo()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Pull another device's changes (read/star/feeds) from the sync
            // folder first, then refresh feeds over the network (throttled).
            store.syncFromDisk()
            if signedInToPlus {
                plusStore.loadDrafts()
            }
            if autoRefreshEnabled { store.refreshOnActivation(honorThrottle: true) }
        }
        // Periodic auto-refresh is driven app-wide by BackgroundRefreshController
        // (in NookApp) so it keeps running when the window is closed.
        .onChange(of: columnVisibility) { _, newValue in
            sidebarVisible = (newValue == .all)
        }
        .onChange(of: LayoutSelectionCoordinator.shared.readerRequest?.id, initial: true) { _, _ in
            guard let request = LayoutSelectionCoordinator.shared.readerRequest else { return }
            LayoutSelectionCoordinator.shared.readerRequest = nil
            store.isBrowserPresented = false
            if request.recommendation,
               UserDefaults.standard.object(forKey: MagazineRecommendationController.enabledKey) as? Bool ?? true {
                let feedback = MagazineRecommendationController()
                feedback.selectLibrary(store.syncFolderURL?.standardizedFileURL.path ?? "local")
                feedback.recordSelection(articleID: request.articleID)
            }
            store.openArticle(id: request.articleID)
        }
        .overlay { browserOverlay }
        .onChange(of: store.isBrowserPresented) { _, presented in
            if presented {
                resolvePresentedBrowserMode()
                browserDragOffset = 0
            }
        }
        .onChange(of: showUnreadBadge) { _, newValue in store.showsUnreadBadge = newValue }
        .onChange(of: signedInToPlus) { _, signedIn in
            if signedIn {
                plusStore.loadDrafts()
                Task { await plusStore.loadContent() }
            }
        }
    }

    /// Opens publishing directly from the main reader window. The retained Plus
    /// store keeps a cancelled writing session available when the sheet is reopened,
    /// while preparation reloads account data changed from the Settings window.
    private func presentComposer(_ target: PlusComposeTarget) {
        plusStore.syncFolder = { ReaderStore.shared.syncFolderURL }
        plusStore.loadDrafts()
        composeSession = ComposeSession(target: target)
        Task { await plusStore.prepareToCompose() }
    }

    /// The window-wide in-app browser bottom sheet, its dimmer, and the fixed
    /// drag grabber, shown when an article is opened in the browser.
    @ViewBuilder
    private var browserOverlay: some View {
        ZStack(alignment: .bottom) {
            if store.isBrowserPresented {
                Color.black
                    .opacity(max(0, 0.32 - browserDragOffset / 1400))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { closeBrowser() }
                    .transition(.opacity)
            }

            if store.isBrowserPresented, store.hasSelectedArticle {
                SelectedArticleBrowserPanel(
                    store: store,
                    style: readerStyle,
                    linkOpensInApp: readerLinkBehavior == .inApp,
                    dragOffset: $browserDragOffset,
                    onClose: closeBrowser
                )
                .transition(.move(edge: .bottom))
            }

            // Grabber lives outside the sheet (does not move with it) so its
            // drag gesture isn't cancelled as the sheet slides down.
            if store.isBrowserPresented {
                browserGrabber
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 52)
                    .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: store.isBrowserPresented)
        .allowsHitTesting(store.isBrowserPresented)
    }
}

private extension ContentView {
    func resolvePresentedBrowserMode() {
        // Resolve in the event handler, outside root body observation.
        if let article = store.selectedArticle {
            store.browserMode = store.resolvedBrowserMode(for: article)
        }
    }

    func closeBrowser() {
        withAnimation(.easeInOut(duration: 0.28)) {
            store.isBrowserPresented = false
            browserDragOffset = 0
        }
    }

    /// The sheet's drag handle. Kept outside the sheet's `.offset` so the drag
    /// gesture's own view never moves — otherwise macOS cancels the in-flight
    /// gesture as the view slides, producing jitter.
    var browserGrabber: some View {
        Capsule()
            .fill(.quaternary)
            .frame(width: 38, height: 5)
            .frame(width: 160, height: 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { value in browserDragOffset = max(0, value.translation.height) }
                    .onEnded { value in
                        if value.translation.height > 120 {
                            closeBrowser()
                        } else {
                            withAnimation(.easeOut(duration: 0.2)) { browserDragOffset = 0 }
                        }
                    }
            )
    }

    @MainActor
    func chooseSyncFolder() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose iCloud Sync Folder")
        panel.message = String(localized: "Pick a folder in iCloud Drive so Nook can keep your feeds in sync across your devices.")
        panel.prompt = String(localized: "Choose")
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true

        if let iCloudDriveURL = FileManager.default.iCloudDriveURL {
            panel.directoryURL = iCloudDriveURL
        }

        let handleSelection: (NSApplication.ModalResponse) -> Void = { response in
            Task { @MainActor in
                guard response == .OK, let directoryURL = panel.url else {
                    return
                }

                store.configureSyncFolder(directoryURL)
            }
        }

        // Make sure Nook is the active, key application before presenting. The
        // sandboxed open panel (and its nested "New Folder" dialog) run out of
        // process, and their text fields only receive input-source (한/영)
        // switching when the hosting app is truly frontmost and key.
        NSApp.activate()

        if let window = NSApplication.shared.modalPresentationWindow {
            window.makeKeyAndOrderFront(nil)
            panel.beginSheetModal(for: window, completionHandler: handleSelection)
        } else {
            panel.begin(completionHandler: handleSelection)
        }
    }
}

private extension NSApplication {
    var modalPresentationWindow: NSWindow? {
        keyWindow ?? mainWindow ?? windows.first { window in
            window.isVisible && !window.isMiniaturized
        }
    }
}

private extension FileManager {
    var iCloudDriveURL: URL? {
        let url = homeDirectoryForCurrentUser
            .appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        return fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }
}

/// Selection-dependent window chrome. Each reads the selected article in its own
/// body so a selection change re-evaluates only these leaves, not `ContentView`.
private struct SelectedStarToolbarButton: View {
    let store: ReaderStore

    var body: some View {
        let isStarred = store.selectedArticle?.isStarred == true
        Button {
            store.toggleSelectedStarred()
        } label: {
            Label(isStarred ? "Unstar" : "Star", systemImage: isStarred ? "star.fill" : "star")
        }
        .disabled(store.selectedArticle == nil)
    }
}

private struct SelectedMarkReadToolbarButton: View {
    let store: ReaderStore

    var body: some View {
        Button {
            store.markSelectedRead()
        } label: {
            Label("Mark Read", systemImage: "checkmark.circle")
        }
        .disabled(store.selectedArticle == nil)
    }
}

private struct SelectedShareToolbarMenu: View {
    let store: ReaderStore

    /// Stands in while nothing is selected. The item stays in the toolbar, disabled
    /// like Star and Mark Read: removing it when a switch cleared the selection made
    /// SwiftUI rebuild the toolbar's items.
    private static let placeholderURL = URL(string: "about:blank")!

    var body: some View {
        let article = store.selectedArticle
        ArticleShareMenu(
            articleURL: article?.url ?? Self.placeholderURL,
            title: article?.title ?? "",
            markdown: { article.map { store.nativeReaderMarkdown(for: $0) } ?? "" }
        ) { copied in
            Label("Share", systemImage: copied ? "checkmark" : "square.and.arrow.up")
        }
        .disabled(article == nil)
    }
}

private struct SelectedArticleBrowserPanel: View {
    let store: ReaderStore
    let style: ReaderStyle
    let linkOpensInApp: Bool
    @Binding var dragOffset: CGFloat
    let onClose: () -> Void

    var body: some View {
        if let article = store.selectedArticle {
            InAppBrowserPanel(
                store: store,
                article: article,
                style: style,
                linkOpensInApp: linkOpensInApp,
                dragOffset: $dragOffset,
                onClose: onClose
            )
        }
    }
}

/// Publishes the menu-bar commands' bindings from a leaf, because they capture the
/// selected article and its parser state. Built here rather than inline in the
/// `.focusedSceneValue` call: the parser action is a closure that returns a
/// closure, and inside a long modifier chain the type checker gave up on `body`.
private struct ReaderCommandActionsPublisher: View {
    let store: ReaderStore
    let isEnabled: Bool

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .focusedSceneValue(\.readerCommandActions, isEnabled ? actions : nil)
    }

    private var actions: ReaderCommandActions {
        let selected = store.selectedArticle
        var switchParser: (@MainActor () -> Void)?
        var refresh: (@MainActor () -> Void)?
        var other: ReaderParserEngine?
        // Offered only where a parser is actually running. With reader content off and
        // no offline copy, the reader shows the feed's own body and nothing was parsed,
        // so an enabled menu item would do nothing at all.
        if let selected,
           store.isBrowserPresented
               || store.usesReaderContentByDefault
               || store.isOfflineSaved(selected.id) {
            let inBrowser = store.isBrowserPresented
            other = inBrowser
                ? store.browserParser(for: selected).other
                : store.displayedReaderParser(for: selected).other
            // Refresh replaces the *native* reader's body, so it is offered only
            // where there is one to replace. The browser reloads by reopening.
            if store.usesReaderContentByDefault || store.isOfflineSaved(selected.id) {
                refresh = { [store] in store.refreshReaderContent(for: selected) }
            }
            switchParser = { [store] in
                // The browser keeps its own copy of the page and re-renders from it, so
                // aim at that surface while it is up rather than starting the native
                // reader's re-extraction behind the sheet.
                if store.isBrowserPresented {
                    store.setBrowserParser(store.browserParser(for: selected).other, for: selected)
                } else {
                    store.setReaderParser(store.displayedReaderParser(for: selected).other, for: selected)
                }
            }
        }
        return ReaderCommandActions(
            refreshAll: store.refreshAll,
            markSelectedRead: store.markSelectedRead,
            toggleSelectedStarred: store.toggleSelectedStarred,
            selectNextArticle: store.selectNextArticle,
            selectPreviousArticle: store.selectPreviousArticle,
            toggleReaderMode: store.toggleBrowserMode,
            switchArticleParser: switchParser,
            otherArticleParser: other,
            refreshArticle: refresh
        )
    }

}

private struct ReaderWorkspaceView: View {
    @Bindable var store: ReaderStore
    @Binding var isInspectorPresented: Bool

    var body: some View {
        HStack(spacing: 0) {
            ReaderDetailView(store: store)

            if isInspectorPresented {
                Divider()

                ArticleInspector(store: store)
                    .frame(width: 300)
                    .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        #if DEBUG
        // Installed here because nothing above this carries an `.id`, so the one
        // registration outlives every article change. Debug only; see `MainThreadLog`.
        .onAppear { MainThreadLog.startWatchdog() }
        #endif
    }
}

private struct FeedSidebar: View {
    @Bindable var store: ReaderStore
    var updateController: UpdateController
    var onChooseSyncFolder: () -> Void
    var onAddFeed: () -> Void
    var onImportOPML: () -> Void
    var onExportOPML: () -> Void
    var drafts: [PlusDraft]
    var onOpenDraft: (PlusDraft) -> Void

    @AppStorage("collapsedFolders") private var collapsedFoldersData = Data()
    @State private var isCreatingFolder = false
    @State private var newFolderName = ""
    @State private var folderPendingDeletion: String?
    @State private var isManagingFolders = false
    @State private var folderPendingRename: String?
    @State private var renameFolderName = ""
    @State private var feedPendingRename: Feed.ID?
    @State private var renameFeedName = ""
    @State private var dropTargetFolder: String?
    @State private var isTopLevelDropTargeted = false
    /// Mirrored by `PlusStore`, so the reader sidebar can expose the writer's
    /// publication without owning another account store.
    @AppStorage(PlusOwnFeed.publicationURLKey) private var ownPublicationURL = ""
    @State private var isFollowingOwnFeed = false
    /// Bumped on each action-bar tap to drive a haptic tick on Force Touch
    /// trackpads (a no-op elsewhere).
    @State private var actionFeedback = 0

    var body: some View {
        #if DEBUG || NOOK_PERFORMANCE_TRACE
        let _ = MainThreadLog.add("sidebar.body", ms: 0)
        #endif
        // The sections sit directly in the List. Wrapping them in one equatable
        // child view collapsed every section into a single row on macOS (only the
        // headers showed), so selection highlights stay cheap through each row's
        // `SidebarSelectionState` instead.
        List(selection: $store.feedSelection) {
            sections
        }
        .listStyle(.sidebar)
        .navigationTitle("Feeds")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                downloadedSourceRow
                filteredSourceRow
                sidebarActionBar
                SyncFolderFooter(store: store, onChoose: onChooseSyncFolder)
                UpdateBanner(updateController: updateController)
            }
            // The footer floats over the sidebar list (safe-area inset), so
            // without a background the rows scroll through it verbatim. Glass
            // keeps it legible while staying native to the translucent sidebar.
            .glassEffect(.regular, in: Rectangle())
        }
        .sheet(isPresented: $isManagingFolders) {
            FolderManagementView(store: store)
        }
        .alert("New Folder", isPresented: $isCreatingFolder) {
            TextField("Folder Name", text: $newFolderName)
            Button("Create") { store.createFolder(newFolderName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Create an empty folder to organize feeds.")
        }
        .confirmationDialog(
            "Remove Folder",
            isPresented: Binding(
                get: { folderPendingDeletion != nil },
                set: { if !$0 { folderPendingDeletion = nil } }
            ),
            presenting: folderPendingDeletion
        ) { folder in
            Button("Remove Folder", role: .destructive) {
                store.removeFolder(folder)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The folder and any feeds inside it will be removed.")
        }
        .alert(
            "Rename Folder",
            isPresented: Binding(
                get: { folderPendingRename != nil },
                set: { if !$0 { folderPendingRename = nil } }
            ),
            presenting: folderPendingRename
        ) { folder in
            TextField("Folder Name", text: $renameFolderName)
            Button("Rename") { store.renameFolder(folder, to: renameFolderName) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Enter a new name for the folder.")
        }
        .alert(
            "Rename Feed",
            isPresented: Binding(
                get: { feedPendingRename != nil },
                set: { if !$0 { feedPendingRename = nil } }
            ),
            presenting: feedPendingRename
        ) { feedID in
            TextField("Feed Name", text: $renameFeedName)
            Button("Rename") { store.renameFeed(feedID, to: renameFeedName) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Enter a new name, or leave empty to use the feed's own name.")
        }
    }

    @ViewBuilder
    private var sections: some View {
        Section("Library") {
            ForEach(SmartSource.library) { source in
                smartSourceRow(source)
            }
        }

        // The writer's publication is still an ordinary RSS feed. Keeping this
        // as a dedicated way into that feed mirrors iOS while preserving all of
        // the native reader's existing offline, search, and read-state behavior.
        if let publication = URL(string: ownPublicationURL) {
            Section {
                ownNookRow(publication: publication)
            }
        }

        if !drafts.isEmpty {
            Section("Drafts") {
                ForEach(drafts) { draft in
                    draftRow(draft)
                }
            }
        }

        if store.hasCategories {
            Section("Categories") {
                ForEach(store.categories) { category in
                    categorySourceRow(category)
                }
            }
        }

        Section {
            if store.feeds.isEmpty && store.feedFolders.isEmpty {
                Text(store.isStorageConfigured ? "Add an RSS or Atom feed." : "Choose a sync folder first.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(store.ungroupedFeeds) { feed in
                    feedRow(feed)
                }

                ForEach(store.feedFolders, id: \.self) { folder in
                    folderHeader(folder)

                    if !collapsedFolders.contains(folder) {
                        ForEach(store.feeds(inFolder: folder)) { feed in
                            feedRow(feed)
                                .padding(.leading, 14)
                        }
                    }
                }
            }
        } header: {
            HStack(spacing: 6) {
                if isTopLevelDropTargeted {
                    Label("Move out of folder", systemImage: "tray.and.arrow.up")
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                } else {
                    Text("Feeds")
                }
                Spacer()
            }
            .padding(.vertical, 3)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(isTopLevelDropTargeted ? 0.2 : 0))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: isTopLevelDropTargeted ? 1.5 : 0)
                    )
            )
            .contentShape(Rectangle())
            .dropDestination(for: String.self) { droppedIDs, _ in
                for id in droppedIDs { store.moveFeed(id, toFolder: "") }
                isTopLevelDropTargeted = false
                return true
            } isTargeted: { targeted in
                withAnimation(.easeOut(duration: 0.1)) {
                    isTopLevelDropTargeted = targeted
                }
            }
        }
    }

    /// Opens the writer's feed immediately when it is already followed, or follows
    /// it first for an account that has never opened My Nook on this Mac.
    @ViewBuilder
    private func ownNookRow(publication: URL) -> some View {
        let feedURL = PlusOwnFeed.feedURL(for: publication)
        if let feed = store.followedFeed(at: feedURL) {
            ownNookLabel(unread: store.unreadCount(feedID: feed.id))
                .tag(feed.id)
                .help("My Nook")
                .accessibilityIdentifier("plus-own-feed")
        } else {
            Button {
                Task { await followOwnFeed(publication: publication) }
            } label: {
                ownNookLabel(unread: 0)
            }
            .buttonStyle(.plain)
            .disabled(isFollowingOwnFeed || !store.isStorageConfigured)
            .help(
                store.isStorageConfigured
                    ? "My Nook"
                    : "Choose a sync folder first")
            .accessibilityIdentifier("plus-own-feed")
        }
    }

    private func ownNookLabel(unread: Int) -> some View {
        HStack(spacing: 8) {
            Label {
                Text("My Nook")
            } icon: {
                if isFollowingOwnFeed {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "square.and.pencil")
                        .foregroundStyle(PlusTheme.accent)
                }
            }
            Spacer(minLength: 8)
            if unread > 0 {
                Text(unread, format: .number)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }

    private func followOwnFeed(publication: URL) async {
        isFollowingOwnFeed = true
        defer { isFollowingOwnFeed = false }
        let feedURL = PlusOwnFeed.feedURL(for: publication)
        do {
            try await store.addFeed(urlString: feedURL.absoluteString)
        } catch {
            store.errorMessage = error.localizedDescription
            return
        }

        // Opening a source should show its list first, not implicitly open whichever
        // article happened to be first in the newly fetched feed.
        store.selectedArticleID = nil
        guard let feed = store.followedFeed(at: feedURL) else {
            store.errorMessage = String(
                localized:
                    "Your publication was followed but couldn't be opened. It is in your feed list.")
            return
        }
        store.feedSelection = [feed.id]
    }

    private func draftRow(_ draft: PlusDraft) -> some View {
        Button {
            onOpenDraft(draft)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(PlusTheme.accent)
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 1) {
                    if draft.displayTitle.isEmpty {
                        Text("Untitled")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(verbatim: draft.displayTitle)
                    }

                    Text(draft.updatedAt, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)

                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(draft.displayTitle.isEmpty ? String(localized: "Untitled") : draft.displayTitle)
        .accessibilityIdentifier("plus-draft-\(draft.id.uuidString)")
    }

    /// The library-management bar at the base of the sidebar — the native home
    /// (à la Xcode's navigator / Mail's mailbox list) for creating feeds and
    /// folders and importing/exporting subscriptions, kept out of the window
    /// toolbar so those global actions don't crowd the article toolbar.
    private var sidebarActionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                // Primary action reads as a proper labeled macOS button (like
                // Reminders' "New List"), so it's unmistakably clickable.
                Button {
                    actionFeedback += 1
                    onAddFeed()
                } label: {
                    Label("Add Feed", systemImage: "plus")
                        .modifier(SidebarCapsuleGlassModifier())
                }
                .buttonStyle(.plain)
                // Allowed during a refresh: adding cancels the in-flight refresh
                // and re-runs it afterward (see ReaderStore.addFeed).
                .disabled(!store.isStorageConfigured)
                .help(store.isStorageConfigured ? "Add a feed" : "Choose a sync folder first")

                Spacer(minLength: 0)

                Button {
                    actionFeedback += 1
                    newFolderName = ""
                    isCreatingFolder = true
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .modifier(SidebarCapsuleGlassModifier())
                }
                .buttonStyle(.plain)
                .help("New Folder")
                .disabled(!store.isStorageConfigured)

                Menu {
                    Button(action: onImportOPML) {
                        Label("Import OPML…", systemImage: "square.and.arrow.down")
                    }
                    .disabled(!store.isStorageConfigured || store.isRefreshing)

                    Button(action: onExportOPML) {
                        Label("Export OPML…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(store.feeds.isEmpty)
                } label: {
                    Image(systemName: "ellipsis")
                        .modifier(SidebarCapsuleGlassModifier())
                }
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Import or export subscriptions (OPML)")
            }
            // Liquid Glass controls: translucent glass shapes that react to
            // hover and press with the system's built-in interactive feedback,
            // at the standard macOS control size.
            .buttonStyle(.glass)
            .menuStyle(.button)
            .controlSize(.large)
            .sensoryFeedback(.levelChange, trigger: actionFeedback)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    /// Per-folder collapsed state, persisted so it is restored on relaunch.
    private var collapsedFolders: Set<String> {
        get { (try? JSONDecoder().decode(Set<String>.self, from: collapsedFoldersData)) ?? [] }
        nonmutating set { collapsedFoldersData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    private func folderHeader(_ folder: String) -> some View {
        let isCollapsed = collapsedFolders.contains(folder)
        return SidebarSelectionState { store.isFolderSelected(folder) } content: { isActive in
            let unread = store.unreadCount(inFolder: folder)

            HStack(spacing: 4) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        if isCollapsed { collapsedFolders.remove(folder) } else { collapsedFolders.insert(folder) }
                    }
                } label: {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(isActive ? Color.white.opacity(0.9) : Color.secondary)
                        .frame(width: 12, height: 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Label(folder, systemImage: "folder")
                    .lineLimit(1)

                Spacer(minLength: 8)

                if unread > 0 {
                    Text(unread, format: .number)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .contentShape(Rectangle())
            .foregroundStyle((isActive && dropTargetFolder != folder) ? Color.white : Color.primary)
            .onTapGesture {
                store.selectFolder(folder)
            }
            .listRowBackground(folderRowBackground(folder: folder, isActive: isActive))
            .dropDestination(for: String.self) { droppedIDs, _ in
                for id in droppedIDs { store.moveFeed(id, toFolder: folder) }
                dropTargetFolder = nil
                return true
            } isTargeted: { targeted in
                withAnimation(.easeOut(duration: 0.1)) {
                    if targeted {
                        dropTargetFolder = folder
                    } else if dropTargetFolder == folder {
                        dropTargetFolder = nil
                    }
                }
            }
            .contextMenu {
                DeferredMenuContent {
                    Button {
                        renameFolderName = folder
                        folderPendingRename = folder
                    } label: {
                        Text("Rename Folder…")
                    }
                    Button(role: .destructive) {
                        folderPendingDeletion = folder
                    } label: {
                        Text("Remove Folder")
                    }
                    if store.feedFolders.count > 1 {
                        Divider()
                        Button {
                            isManagingFolders = true
                        } label: {
                            Text("Delete Multiple Folders…")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func folderRowBackground(folder: String, isActive: Bool) -> some View {
        if dropTargetFolder == folder {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(0.2))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                )
                .padding(.horizontal, 6)
        } else if isActive {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor)
                .padding(.horizontal, 6)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func feedRow(_ feed: Feed) -> some View {
        SourceRow(
            title: feed.displayTitle,
            subtitle: feed.siteDescription,
            systemImage: feed.systemImage,
            iconImage: store.faviconImage(for: feed),
            isRefreshing: store.isRefreshing(feedID: feed.id),
            isUnhealthy: !store.isRefreshing(feedID: feed.id) && feed.healthScore < 0.5,
            updateToken: store.feedUpdateToken(feedID: feed.id),
            count: store.unreadCount(feedID: feed.id)
        )
        .tag(feed.id)
        .draggable(feed.id)
        .contextMenu {
            DeferredMenuContent { feedContextMenu(feed) }
        }
    }

    /// A "Downloaded" entry pinned in the bottom corner of the sidebar, shown only
    /// when the user has saved articles offline. Opens the saved-offline articles.
    @ViewBuilder
    private var downloadedSourceRow: some View {
        if store.hasOfflineArticles {
            Divider()
            SidebarSelectionState { store.feedSelection.isEmpty && store.smartSelection == .offline } content: { isActive in
                Button {
                    store.selectSmartSource(.offline)
                } label: {
                    HStack(spacing: 8) {
                        Label(SmartSource.offline.title, systemImage: SmartSource.offline.systemImage)
                            .font(.callout)
                        Spacer(minLength: 8)
                        let count = store.count(for: .offline)
                        if count > 0 {
                            Text(count, format: .number)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .foregroundStyle(isActive ? Color.white : Color.secondary)
                    .background(
                        isActive
                            ? RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor).padding(.horizontal, 8)
                            : nil
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// A subtle "Filtered" entry pinned in the bottom corner of the sidebar,
    /// tucked below the feeds. Only shown once the user has filters configured,
    /// so it stays out of the way otherwise. Opens the filtered-out articles.
    @ViewBuilder
    private var filteredSourceRow: some View {
        if store.hasFilters {
            Divider()
            SidebarSelectionState { store.feedSelection.isEmpty && store.smartSelection == .filtered } content: { isActive in
                Button {
                    store.selectSmartSource(.filtered)
                } label: {
                    HStack(spacing: 8) {
                        Label(SmartSource.filtered.title, systemImage: SmartSource.filtered.systemImage)
                            .font(.callout)
                        Spacer(minLength: 8)
                        let count = store.count(for: .filtered)
                        if count > 0 {
                            Text(count, format: .number)
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                    .foregroundStyle(isActive ? Color.white : Color.secondary)
                    .background(
                        isActive
                            ? RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor).padding(.horizontal, 8)
                            : nil
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func smartSourceRow(_ source: SmartSource) -> some View {
        SidebarSelectionState { store.feedSelection.isEmpty && store.smartSelection == source } content: { isActive in
            Button {
                store.selectSmartSource(source)
            } label: {
                HStack(spacing: 8) {
                    Label(source.title, systemImage: source.systemImage)
                    Spacer(minLength: 8)
                    let count = store.count(for: source)
                    if count > 0 {
                        Text(count, format: .number)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .listRowBackground(
                isActive
                    ? RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor).padding(.horizontal, 6)
                    : nil
            )
        }
    }

    private func categorySourceRow(_ category: ArticleCategory) -> some View {
        SidebarSelectionState { store.feedSelection.isEmpty && store.categorySelection == category.id } content: { isActive in
            Button {
                store.selectCategory(category.id)
            } label: {
                HStack(spacing: 8) {
                    Label {
                        Text(category.name.isEmpty ? String(localized: "Untitled") : category.name)
                    } icon: {
                        Circle().fill(Color(nookHex: category.colorHex)).frame(width: 10, height: 10)
                    }
                    Spacer(minLength: 8)
                    let count = store.count(forCategory: category.id)
                    if count > 0 {
                        Text(count, format: .number)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(isActive ? Color.white.opacity(0.85) : Color.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .listRowBackground(
                isActive
                    ? RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.accentColor).padding(.horizontal, 6)
                    : nil
            )
        }
    }

    /// Acts on the whole feed selection when the right-clicked feed is part of
    /// a multi-selection; otherwise just on that feed. "Open Site" is disabled
    /// for multiple feeds; the rest run on all of them at once.
    @ViewBuilder
    private func feedContextMenu(_ feed: Feed) -> some View {
        let selected = store.selectedFeedIDs
        let targets = (selected.contains(feed.id) && selected.count > 1) ? selected : [feed.id]
        let isMultiple = targets.count > 1

        Button {
            store.refreshFeeds(ids: targets)
        } label: {
            Text(isMultiple ? "Refresh \(targets.count) Feeds" : "Refresh Feed")
        }

        Button {
            store.markFeedsRead(ids: targets)
        } label: {
            Text(isMultiple ? "Mark \(targets.count) Feeds as Read" : "Mark Feed as Read")
        }

        if !isMultiple {
            Button {
                renameFeedName = feed.displayTitle
                feedPendingRename = feed.id
            } label: {
                Text("Rename Feed…")
            }
        }

        if isMultiple {
            Button("Open Site") {}
                .disabled(true)
        } else {
            Link("Open Site", destination: feed.siteURL)
        }

        Menu("Move to Folder") {
            Button("None") {
                targets.forEach { store.moveFeed($0, toFolder: "") }
            }
            if !store.feedFolders.isEmpty {
                Divider()
                ForEach(store.feedFolders, id: \.self) { folder in
                    Button(folder) {
                        targets.forEach { store.moveFeed($0, toFolder: folder) }
                    }
                }
            }
        }

        Menu("Reading View") {
            readingViewChoice("Use Default", mode: nil, current: feed.preferredViewMode, targets: targets)
            Divider()
            readingViewChoice("Reader Mode", mode: .reader, current: feed.preferredViewMode, targets: targets)
            readingViewChoice("Original Page", mode: .original, current: feed.preferredViewMode, targets: targets)
        }

        Divider()

        Button(role: .destructive) {
            store.removeFeeds(ids: targets)
        } label: {
            Text(isMultiple ? "Remove \(targets.count) Feeds" : "Remove Feed")
        }
    }

    @ViewBuilder
    private func readingViewChoice(
        _ title: LocalizedStringKey,
        mode: ReaderViewMode?,
        current: ReaderViewMode?,
        targets: [Feed.ID]
    ) -> some View {
        Button {
            store.setPreferredViewMode(mode, feedIDs: targets)
        } label: {
            if current == mode {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}

/// Evaluates a sidebar row's "is this the current source" in its own body.
///
/// The sidebar's body builds every feed row, so a selection read there re-ran all
/// of them (and their menus) on every source switch. Reading it here confines that
/// observation to the one row whose highlight it decides.
private struct SidebarSelectionState<Content: View>: View {
    let isActive: () -> Bool
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(isActive())
    }
}

/// A context menu's items as a child view, built when the menu needs them rather
/// than with the row (same reason as `ArticleRowMenu`): the feed menu sorts the
/// folder list and reads the feed selection.
private struct DeferredMenuContent<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
    }
}

private struct SidebarCapsuleGlassModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .frame(height: 30)
            .glassEffect(
                .regular
                    .tint(Color.primary.opacity(0.08))
                    .interactive(),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5)
            }
    }
}

private struct SyncFolderFooter: View {
    @Bindable var store: ReaderStore
    var onChoose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()

            Button(action: onChoose) {
                HStack(spacing: 8) {
                    Image(systemName: store.isStorageConfigured ? "checkmark.icloud" : "icloud")
                        .foregroundStyle(store.isStorageConfigured ? Color.secondary : Color.accentColor)
                        .imageScale(.large)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.isStorageConfigured ? "Sync Folder" : "Choose iCloud Folder")
                            .font(.callout)

                        if let name = store.syncFolderName {
                            Text(name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(SidebarActionButtonStyle())
            // Full path is intentionally hidden; it reveals as a native tooltip on hover.
            .help(store.syncFolderDisplayPath ?? String(localized: "Choose iCloud Sync Folder"))
            .padding(6)
        }
        .background(.bar)
    }
}

/// A quiet, non-modal "update available" chip pinned to the very bottom of the
/// sidebar, below the sync-folder footer. It only appears once a background
/// check finds an update and never interrupts the user. Tapping the chip opens
/// a small popover where the user can start the update (which hands off to
/// Sparkle's standard release-notes/install flow).
private struct UpdateBanner: View {
    let updateController: UpdateController
    @State private var showDetails = false

    var body: some View {
        if let version = updateController.pendingUpdateVersion {
            VStack(spacing: 0) {
                Divider()

                Button { showDetails = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.circle.fill")
                            .imageScale(.small)
                        Text("Update available")
                            .fontWeight(.medium)
                        Spacer(minLength: 0)
                        Text(version)
                            .opacity(0.9)
                    }
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .frame(maxWidth: .infinity)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .help("A new version of Nook is available")
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .popover(isPresented: $showDetails, arrowEdge: .top) {
                    UpdatePopover(version: version, controller: updateController) {
                        showDetails = false
                    }
                }
            }
            .background(.bar)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The tooltip-style popover shown when the update chip is tapped: version info
/// plus the actions. "Update" hands off to Sparkle's standard install flow.
private struct UpdatePopover: View {
    let version: String
    let controller: UpdateController
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Image(systemName: "sparkles").foregroundStyle(.tint)
                Text("New Version Available").font(.headline)
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Current").foregroundStyle(.secondary)
                    Text(controller.currentVersion)
                }
                GridRow {
                    Text("New").foregroundStyle(.secondary)
                    Text(version).fontWeight(.semibold)
                }
                if let date = controller.pendingUpdateDate {
                    GridRow {
                        Text("Released").foregroundStyle(.secondary)
                        Text(date.localized(date: .abbreviated, time: .omitted))
                    }
                }
            }
            .font(.callout)

            HStack {
                Button("Later") { onDismiss() }
                Spacer()
                Button("Update") {
                    onDismiss()
                    controller.checkForUpdates()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 260)
    }
}

/// A sidebar footer button style with native hover and pressed highlights so
/// the control clearly reads as tappable.
private struct SidebarActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(fillColor)
                )
                .onHover { isHovering = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }

        private var fillColor: Color {
            if configuration.isPressed { return Color.primary.opacity(0.14) }
            if isHovering { return Color.primary.opacity(0.07) }
            return .clear
        }
    }
}

private struct SourceRow: View {
    var title: String
    var subtitle: String?
    var systemImage: String
    var iconImage: Image?
    var isRefreshing: Bool
    var isUnhealthy: Bool
    var updateToken: Int
    var count: Int

    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        iconImage: Image? = nil,
        isRefreshing: Bool = false,
        isUnhealthy: Bool = false,
        updateToken: Int = 0,
        count: Int
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.iconImage = iconImage
        self.isRefreshing = isRefreshing
        self.isUnhealthy = isUnhealthy
        self.updateToken = updateToken
        self.count = count
    }

    var body: some View {
        #if DEBUG || NOOK_PERFORMANCE_TRACE
        let _ = MainThreadLog.add("sidebar.row", ms: 0)
        #endif
        Label {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if isUnhealthy {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help("Last refresh failed.")
                }

                if count > 0 {
                    Text(count, format: .number)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } icon: {
            ZStack {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .transition(.opacity.combined(with: .scale(scale: 0.85)))
                } else if let iconImage {
                    iconImage
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                } else {
                    Image(systemName: systemImage)
                        .frame(width: 16, height: 16)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .frame(width: 16, height: 16)
            .animation(.easeInOut(duration: 0.18), value: isRefreshing)
            .feedActivityFlash(trigger: updateToken)
        }
    }
}

#if DEBUG
/// The article list's scroll view and frame clock, for `PerfDriver`. Only exists
/// while a `-NookPerfScript` run is in progress; otherwise the probe is inert.
@MainActor
enum PerfListScrollTarget {
    static let isEnabled = PerfLaunch.value(for: "-NookPerfScript") != nil
    fileprivate static weak var probe: PerfDisplayLinkProbe.ProbeView?
    private static var frameWaiters: [CheckedContinuation<Void, Never>] = []
    private static var frameGeneration = 0

    /// The `NSScrollView` hosting the article `List`, re-resolved if the list was
    /// rebuilt (an empty-state branch swaps it out).
    static var scrollView: NSScrollView? { probe?.resolveScrollView() }
    static var tableView: NSTableView? { scrollView?.documentView as? NSTableView }

    /// Runs the display link only inside a scenario, so it is not main-thread work
    /// while the driver waits for the app to settle.
    static func setRecording(_ recording: Bool) { probe?.link?.isPaused = !recording }

    /// Resumes on the next display-link callback, so the driver does exactly one
    /// unit of work per vsync. Falls back after 250ms so a paused or detached link
    /// cannot hang a run; a fallback is logged and makes the run suspect.
    static func nextFrame() async {
        let generation = frameGeneration
        await withCheckedContinuation { continuation in
            frameWaiters.append(continuation)
            armFrameFallback(for: generation)
        }
    }

    /// A running link that stays silent this many 250ms checks (5s) has stopped
    /// delivering — an occluded window, a sleeping display — without pausing.
    private static let stalledLinkChecks = 20

    private static func armFrameFallback(for generation: Int, checks: Int = 1) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard frameGeneration == generation else { return }
            if let link = probe?.link, !link.isPaused {
                guard checks >= stalledLinkChecks else {
                    armFrameFallback(for: generation, checks: checks + 1)
                    return
                }
                // Nothing will resume the driver, and run.sh waits on the app
                // with `open -W`, so end the run as invalid instead of hanging.
                MainThreadLog.note("perf.driver.error", extra: "reason=displaylink-stalled waitedMs=\(checks * 250)")
                MainThreadLog.flush()
                NSApp.terminate(nil)
                return
            }
            MainThreadLog.note("perf.frame.timeout")
            resumeFrameWaiters()
        }
    }

    fileprivate static func resumeFrameWaiters() {
        frameGeneration &+= 1
        let waiters = frameWaiters
        frameWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

/// Attached as the article `List`'s background: a sibling of the table, so — unlike
/// a row — it is never removed or reused as rows scroll out.
struct PerfDisplayLinkProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ nsView: ProbeView, context: Context) {}

    @MainActor
    final class ProbeView: NSView {
        fileprivate var link: CADisplayLink?
        private weak var cachedScrollView: NSScrollView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            link?.invalidate()
            link = nil
            cachedScrollView = nil
            guard window != nil, PerfListScrollTarget.isEnabled else { return }
            PerfListScrollTarget.probe = self
            let link = displayLink(target: self, selector: #selector(frame(_:)))
            link.isPaused = !MainThreadLog.isScenarioActive
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The table scroll view that overlaps this background, found by walking up
        /// from the probe and searching each ancestor's subtree, nearest first, so
        /// the sidebar's `List` is never picked.
        func resolveScrollView() -> NSScrollView? {
            if let cached = cachedScrollView, cached.window === window { return cached }
            guard window != nil else { return nil }
            if let enclosingScrollView {
                cachedScrollView = enclosingScrollView
                return enclosingScrollView
            }
            let center = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            var ancestor = superview
            while let current = ancestor {
                if let found = Self.tableScrollView(in: current, containing: center) {
                    cachedScrollView = found
                    return found
                }
                ancestor = current.superview
            }
            return nil
        }

        private static func tableScrollView(in view: NSView, containing point: NSPoint) -> NSScrollView? {
            if let scrollView = view as? NSScrollView, scrollView.documentView is NSTableView,
               scrollView.convert(scrollView.bounds, to: nil).contains(point) {
                return scrollView
            }
            for subview in view.subviews {
                if let found = tableScrollView(in: subview, containing: point) { return found }
            }
            return nil
        }

        @objc private func frame(_ link: CADisplayLink) {
            MainThreadLog.recordFrame(timestamp: link.timestamp, targetTimestamp: link.targetTimestamp)
            PerfListScrollTarget.resumeFrameWaiters()
        }
    }
}
#endif

/// Progress and empty-state observations stay outside the list's body.
private struct ArticleListEmptyState: View {
    let store: ReaderStore
    let onAddFeed: () -> Void

    var body: some View {
        let state = store.articleEmptyState
        ContentUnavailableView {
            Label(state.title, systemImage: state.symbol)
        } description: {
            Text(state.message)
        } actions: {
            if state == .search {
                Button("Clear Search") { store.searchText = "" }
            } else if state == .subscriptions {
                Button("Add Feed", action: onAddFeed).buttonStyle(.borderedProminent)
            } else if state == .feed || state == .all || state == .today {
                Button("Refresh") {
                    if store.feedSelection.isEmpty { store.refreshAll() }
                    else { store.refreshFeeds(ids: store.selectedFeedIDs) }
                }.disabled(store.isRefreshing)
            } else {
                Button("View All Articles") { store.selectSmartSource(.all) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct ArticleListDownloadButton: View {
    let store: ReaderStore
    @Binding var showDownloadPicker: Bool

    var body: some View {
        if let progress = store.offlineDownloadProgress {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("\(progress.completed)/\(progress.total)").monospacedDigit()
            }
        } else if !store.visibleArticles.isEmpty {
            Button {
                showDownloadPicker = true
            } label: {
                Label("Download for Offline", systemImage: "arrow.down.circle")
            }
            .help("Choose articles in this list to save for offline reading")
        }
    }
}

private struct ArticleListView: View {
    @Bindable var store: ReaderStore
    let onAddFeed: () -> Void
    @AppStorage(ReaderStore.translateListTitlesKey) private var translateListTitles = false
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system
    @AppStorage(TranslationSettings.titleProviderKey) private var titleProvider = TranslationProvider.appleIntelligence.rawValue
    @AppStorage(TranslationSettings.geminiKeyConfiguredKey) private var geminiKeyConfigured = false
    private let titleTranslator = ListTitleTranslator.shared
    @State private var showDownloadPicker = false

    var body: some View {
        Group {
            #if DEBUG
            // Passes over the list, so the per-row counters below can be read as a
            // rate rather than a total: rows-per-pass is the list's real cost, and a
            // pass nobody asked for is a different defect from a pass that is too
            // expensive.
            let _ = MainThreadLog.add("list.body", ms: 0)
            #endif
            if !store.isStorageConfigured {
                ContentUnavailableView {
                    Label("Choose a Sync Folder", systemImage: "icloud")
                } description: {
                    Text("Nook stores its RSS library in a folder you choose, so iCloud Drive can sync it like a vault.")
                }
            } else if store.listWindow.totalCount == 0 {
                ArticleListEmptyState(store: store, onAddFeed: onAddFeed)
            } else if MacListBackend.current == .table {
                ArticleTableRowsHost(store: store, titleTranslator: titleTranslator, translatesTitles: translateListTitles)
            } else {
                ArticleListRows(store: store, titleTranslator: titleTranslator, translatesTitles: translateListTitles)
            }
        }
        // The source is shown by the toolbar breadcrumb instead, so no column
        // title here (avoids duplicating it in the toolbar).
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "Search Articles")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ArticleListDownloadButton(store: store, showDownloadPicker: $showDownloadPicker)
            }
        }
        .sheet(isPresented: $showDownloadPicker) {
            OfflineDownloadPicker(store: store, onDone: { showDownloadPicker = false })
                .frame(width: 520, height: 560)
        }
        .safeAreaInset(edge: .bottom) {
            ArticleListStatusBar(store: store)
        }
        .onChange(of: store.searchText) { _, _ in
            store.debounceSearch()
        }
        .onAppear {
            configureTitleTranslator()
            // A replacement rebuilds the List's identity, so no row holds a box
            // past it; idle boxes go before the new rows intern theirs.
            store.listWindow.onReplacement = { [titleTranslator] in titleTranslator.releaseIdleBoxes() }
        }
        .onChange(of: translateListTitles) { _, _ in configureTitleTranslator() }
        .onChange(of: appLanguage) { _, _ in configureTitleTranslator() }
        .onChange(of: titleProvider) { _, _ in configureTitleTranslator() }
        .onChange(of: geminiKeyConfigured) { _, _ in configureTitleTranslator() }
    }

    /// Feeds the shared title translator the current on/off flag and target
    /// language (mirrors the iOS wiring). Off/switch cancels in-flight work.
    private func configureTitleTranslator() {
        titleTranslator.configure(
            enabled: translateListTitles,
            targetLanguageName: titleTargetLanguageName,
            targetLanguageCode: titleTargetLanguageCode
        )
    }

    private var titleTargetLocale: Locale {
        appLanguage == .system ? Locale.current : appLanguage.locale
    }

    private var titleTargetLanguageName: String {
        let language = titleTargetLocale.language
        if let script = language.script?.identifier {
            if script == "Hans" { return "Simplified Chinese" }
            if script == "Hant" { return "Traditional Chinese" }
        }
        let code = language.languageCode?.identifier ?? "en"
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? code
    }

    private var titleTargetLanguageCode: String {
        titleTargetLocale.language.languageCode?.identifier ?? "en"
    }
}

/// Captures the window before building the List. The row child receives a value,
/// not an observation of live rows: replacing List identity cannot also update
/// the old child with the new window. Binding-driven List passes keep equal child
/// inputs, so selection changes do not re-evaluate the per-row closure.
private struct ArticleListRows: View {
    @Bindable var store: ReaderStore
    let titleTranslator: ListTitleTranslator
    let translatesTitles: Bool

    var body: some View {
        let rows = store.listWindow.rows
        List(selection: $store.selectedArticleID) {
            ArticleListRowContents(rows: rows, store: store, titleTranslator: titleTranslator,
                                   translatesTitles: translatesTitles)
        }
        // Toggling title translation swaps every row between the plain and the
        // translating layout. A fresh table measures them from scratch: a row
        // whose cached translation appears with the swap is the case the native
        // list keeps the old height for (see `synchronizeNativeListRowHeight`).
        .id(ArticleListIdentity(generation: store.listGeneration, translatesTitles: translatesTitles))
        .listStyle(.inset)
        // Same contract as iOS: no new title translation starts mid-scroll (its
        // reveal and streamed text re-measure rows), and settling drains the
        // queue. A List replaced or removed mid-scroll never reports `.idle`.
        .onScrollPhaseChange { _, phase in
            #if DEBUG
            MainThreadLog.add("list.scroll.phase", ms: 0)
            #endif
            titleTranslator.setScrolling(phase != .idle)
        }
        .onDisappear { titleTranslator.setScrolling(false) }
        #if DEBUG
        .background { PerfDisplayLinkProbe().accessibilityHidden(true) }
        #endif
        .onKeyPress(.return) {
            guard let article = store.selectedArticle else { return .ignored }
            withAnimation(.easeInOut(duration: 0.3)) {
                store.presentBrowser(for: article)
            }
            return .handled
        }
    }
}

/// The AppKit table backend (`MacListBackend.table`). Reads the selection, so a
/// selection change re-runs this small body and the table's `updateNSView`;
/// rows reach the table through `ArticleListWindow.observer`, not through here.
private struct ArticleTableRowsHost: View {
    let store: ReaderStore
    let titleTranslator: ListTitleTranslator
    let translatesTitles: Bool

    var body: some View {
        ArticleTableRows(store: store, titleTranslator: titleTranslator, translatesTitles: translatesTitles,
                         selectedID: store.selectedArticleID)
            // Scrolls under the toolbar like the List; AppKit insets the content.
            .ignoresSafeArea(.container, edges: .top)
            #if DEBUG
            .background { PerfDisplayLinkProbe().accessibilityHidden(true) }
            #endif
    }
}

private struct ArticleListIdentity: Hashable {
    let generation: Int
    let translatesTitles: Bool
}

private struct ArticleListRowContents: View {
    let rows: [ArticleRowModel]
    let store: ReaderStore
    let titleTranslator: ListTitleTranslator
    let translatesTitles: Bool

    var body: some View {
        #if DEBUG
        let _ = MainThreadLog.add("list.rows.body", ms: 0)
        #endif
        ForEach(rows) { row in
            #if DEBUG
            // The closure itself, which runs per row per pass whatever
            // SwiftUI decides about the row's body. It only wraps a value now:
            // the feed, offline and translation lookups moved into the model or
            // the row's own body.
            let _ = MainThreadLog.add("list.rowcontent", ms: 0)
            #endif
            ArticleRow(model: row, titleTranslator: titleTranslator, translatesTitles: translatesTitles)
                .equatable()
                .tag(row.id)
                // One appearance hook each: the translator tracks visible rows
                // even while translation is off, so turning it on translates
                // what is on screen.
                .onAppear {
                    titleTranslator.rowAppeared(id: row.id, title: row.title)
                    store.listWindow.rowAppeared(id: row.id)
                }
                .onDisappear { titleTranslator.rowDisappeared(id: row.id) }
                // One view value each, not a tree each. Both closures are
                // re-run whenever this row's content is re-evaluated —
                // measured at 8,865 times in half a minute of scrolling,
                // against 650 evaluations of the row's own body — and
                // spelling the items out inline meant building ten views,
                // a nested category menu among them, every one of those
                // times, for a menu nobody had opened. A child view's
                // `body` is SwiftUI's to call when it actually needs the
                // items; the counters inside them say whether it does.
                .contextMenu { ArticleRowMenu(store: store, id: row.id) }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    ArticleRowSwipeActions(store: store, id: row.id)
                }
        }
    }
}

/// The row's context menu, as a view rather than a closure body.
///
/// See the note at the call site: this exists so the list's per-row content stays a
/// value, not ten views built on every pass over a thousand rows. It holds only
/// the id and resolves the article when it is built, so its labels follow the
/// current read/star state; an offline stand-in resolves from the displayed result.
struct ArticleRowMenu: View {
    let store: ReaderStore
    let id: Article.ID

    var body: some View {
        #if DEBUG
        let _ = MainThreadLog.add("list.row.menu", ms: 0)
        #endif
        if let article = store.listedArticle(withID: id) {
            Button(article.isRead ? "Mark as Unread" : "Mark as Read") {
                store.setRead(articleID: article.id, isRead: !article.isRead)
            }
            Button(article.isStarred ? "Remove Star" : "Star") {
                store.toggleStarred(articleID: article.id)
            }
            Button(store.isOfflineSaved(article.id) ? "Remove Download" : "Save for Offline") {
                if store.isOfflineSaved(article.id) {
                    store.removeOffline(article.id)
                } else {
                    store.saveOffline(article)
                }
            }
            Menu("Categories") {
                CategoryMenuItems(store: store, article: article)
            }
            Divider()
            Link("Open in Browser", destination: article.url)
        }
    }
}

/// The row's leading swipe actions, for the same reason as `ArticleRowMenu`.
private struct ArticleRowSwipeActions: View {
    let store: ReaderStore
    let id: Article.ID

    var body: some View {
        #if DEBUG
        let _ = MainThreadLog.add("list.row.swipe", ms: 0)
        #endif
        let article = store.listedArticle(withID: id)
        let isRead = article?.isRead ?? false
        let isStarred = article?.isStarred ?? false
        Button {
            store.setRead(articleID: id, isRead: !isRead)
        } label: {
            Label(
                isRead ? "Mark as Unread" : "Mark as Read",
                systemImage: isRead ? "circle" : "checkmark.circle.fill"
            )
        }
        .tint(.accentColor)

        Button {
            store.toggleStarred(articleID: id)
        } label: {
            Label(
                isStarred ? "Remove Star" : "Star",
                systemImage: isStarred ? "star.slash.fill" : "star.fill"
            )
        }
        .tint(.yellow)
    }
}

/// One article-list row, drawn from its model alone.
///
/// Creating a row is what a source switch and a key-repeat scroll pay for every
/// row that comes into view, so nothing here looks anything up that the model
/// could have carried: the feed title and offline flag are in the model, the
/// translation block exists only once there is a translation to show, and the
/// category chips (resolved live, so a rename shows) are built only for a row
/// that has categories. Equatable on the model: a pass over the list that hands
/// a row the same model leaves its body alone.
///
/// With list-title translation off, the row is the plain layout: no translation
/// box, slot, reveal preference or native row-height probe. The probe alone is an
/// AppKit view inside every row's hosting view, and each of these is set up for
/// every row that scrolls into view whether or not a title ever translates.
private struct ArticleRow: View, Equatable {
    let model: ArticleRowModel
    let titleTranslator: ListTitleTranslator
    let translatesTitles: Bool

    nonisolated static func == (lhs: ArticleRow, rhs: ArticleRow) -> Bool {
        lhs.model == rhs.model && lhs.titleTranslator === rhs.titleTranslator
            && lhs.translatesTitles == rhs.translatesTitles
    }

    var body: some View {
        #if DEBUG
        // Counted, not logged: the article list is a thousand rows, and the
        // question a stall raises is how many of them were re-evaluated, which a
        // line each would answer unreadably.
        let _ = MainThreadLog.add("list.row", ms: 0)
        #endif
        if translatesTitles {
            TranslatingArticleRow(model: model, titleTranslator: titleTranslator)
        } else {
            ArticleRowLayout(model: model) { EmptyView() }
        }
    }
}

/// A row while list-title translation is on: the layout plus the title's
/// translation slot, and the native row-height sync that the slot's reveal needs.
private struct TranslatingArticleRow: View {
    let model: ArticleRowModel
    let titleTranslator: ListTitleTranslator
    /// Reveal progress of the translated-title block, used only to detect that
    /// the row height moved. Badges never move it — they live inline in the
    /// metadata line, so their arrival costs no height.
    @State private var rowRevealProgress: CGFloat = 0

    var body: some View {
        // Interned on the row's first body, never ahead of it for the whole
        // window: rows that never come into view never get a box.
        let translationBox = titleTranslator.box(for: model.id, title: model.title)
        ArticleRowLayout(model: model) {
            ListTitleTranslationSlot(
                title: model.title,
                box: translationBox,
                translator: titleTranslator
            )
        }
        .onPreferenceChange(
            NativeListRowRevealProgressKey.self
        ) { rowRevealProgress = $0 }
        // Observe the per-title revision at the row root. macOS native lists can
        // otherwise keep the height measured when a freshly inserted article had
        // no translation block, even though the child view later grows correctly.
        // (Categories no longer feed this: their line's height is reserved up
        // front, so a badge arriving never changes the row height.)
        .synchronizeNativeListRowHeight(
            progress: rowRevealProgress,
            layoutRevision: translationBox.layoutRevision
        )
    }
}

/// The row's content. `translation` sits under the title line, inside the
/// zero-spacing title group.
struct ArticleRowLayout<Translation: View>: View {
    let model: ArticleRowModel
    @ViewBuilder let translation: () -> Translation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(model.isRead ? Color.clear : Color.accentColor)
                .frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { dimension in
                    dimension[VerticalAlignment.center] + 3
                }

            VStack(alignment: .leading, spacing: 5) {
                // Title + its translation share a zero-spacing group so the
                // collapsed (height-zero) block leaves no gap above the summary.
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(model.title)
                            .fontWeight(model.isRead ? .regular : .semibold)
                            .lineLimit(2)

                        if model.isStarred {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                                .accessibilityLabel("Starred")
                        }

                        if model.isSavedOffline {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Saved offline")
                        }
                    }

                    translation()
                }

                Text(model.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                // Badges share the metadata line, because this outline-backed
                // list never re-measures a live row: category chips arriving
                // seconds later (keyword rules, then the AI classifier) must not
                // change the row's height, or they render clipped. On one line
                // the chips only consume width — the invisible chip pins the
                // line's height from the first layout, so even that is settled
                // before any category exists. (Re-identifying the row with a
                // fresh `.id` re-measured it, but corrupted the list's
                // swipe-action rendering from then on; a reserved badge line
                // put a visible gap under every untagged row.)
                HStack(spacing: 6) {
                    Text(model.feedDisplayTitle ?? ArticleRowStrings.unknownFeed)
                    Text(verbatim: ArticleRowStrings.separator)
                    RelativeTimeText(model.publishedAt)
                    Text(verbatim: ArticleRowStrings.separator)
                    ArticleReadingTimeLabel(id: model.id, fallback: model.readMinutes)

                    if !model.categories.isEmpty {
                        ArticleRowCategoryBadges(ids: model.categories)
                            .transition(.opacity)
                    }
                    Text(verbatim: "\u{200B}")
                        .font(.caption2.weight(.medium))
                        .padding(.vertical, 2)
                        .opacity(0)
                        .accessibilityHidden(true)
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .animation(
                    ReaderStore.shared.isBulkCategorizing || reduceMotion
                        ? nil : .smooth(duration: 0.28),
                    value: model.categories
                )
                // A hosting cell is reused for another article while scrolling.
                // Seed that article's metadata as a new subtree, so its different
                // categories do not animate the old feed/date/text into the new
                // row. Same-article tag arrivals still animate; table-row identity
                // and its native swipe actions are unchanged.
                .id(model.id)
            }
        }
        .padding(.vertical, 8)
    }
}

/// The metadata line's localized strings, resolved once instead of per row.
///
/// A `Text` built from a localized key resolves it against the environment's
/// locale, and on macOS that lookup re-reads and re-parses the app's string table
/// each time (`_copyStringTable` under `localizedAttributedStringForKey`). The
/// row's three keys cost about 4 ms of every row entering view while scrolling,
/// a sixth of the main thread's work in a constant scroll. The UI language only
/// changes with a relaunch, so the resolved strings never go stale.
@MainActor
private enum ArticleRowStrings {
    static let separator = String(localized: "·")
    static let unknownFeed = String(localized: "Unknown Feed")
    private static var minutes: [Int: String] = [:]

    static func readMinutes(_ count: Int) -> String {
        if let cached = minutes[count] { return cached }
        let string = String(localized: "\(count) min", locale: AppLanguage.formattingLocale)
        minutes[count] = string
        return string
    }
}

/// A row's category chips, resolved from the live definitions so a rename or
/// recolor in Settings shows at once. Its own view so only tagged rows observe
/// the category definitions.
private struct ArticleRowCategoryBadges: View {
    let ids: [String]

    var body: some View {
        let categories = ReaderStore.shared.categories(forIDs: ids)
        if !categories.isEmpty {
            // Never compressed: a squeezed-to-nothing chip would
            // read as the tag silently missing. The feed title is
            // what truncates in a narrow column.
            CategoryBadges(categories)
                .fixedSize()
                .transition(.opacity)
        }
    }
}

private struct ArticleListStatusBar: View {
    @Bindable var store: ReaderStore

    var body: some View {
        HStack(spacing: 8) {
            if store.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                Text("Refreshing")
            } else if let errorMessage = store.errorMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(errorMessage)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("\(store.unreadCount()) unread")
            }

            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(.bar)
    }
}

/// Modifier state belongs to each control so holding Command never invalidates
/// the reader body or restarts its translation work. Resolve click-time flags too
/// for rapid Command-clicks and keyboard activation between state updates.
struct ReaderArticleLink<Label: View>: View {
    let url: URL
    var openInApp: (() -> Void)? = nil
    @ViewBuilder var label: (Bool) -> Label
    @State private var commandPressed = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            let flags = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            if commandPressed || flags.contains(.command) || openInApp == nil {
                openURL(url)
            } else {
                openInApp?()
            }
        } label: {
            label(commandPressed)
        }
        .onModifierKeysChanged(mask: .command) { _, keys in
            commandPressed = keys.contains(.command)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            commandPressed = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            commandPressed = NSEvent.modifierFlags.contains(.command)
        }
    }
}

/// Reserve both captions so the floating bar's other controls stay in place.
struct ReaderArticleLinkLabel: View {
    let title: LocalizedStringKey
    let commandPressed: Bool

    var body: some View {
        Label {
            ZStack {
                Text(title).hidden().accessibilityHidden(true)
                Text("Open in Browser").hidden().accessibilityHidden(true)
                Text(commandPressed ? LocalizedStringKey("Open in Browser") : title)
            }
        } icon: { Image(systemName: "safari") }
    }
}

/// Makes the large reader title read as an interactive control: it tints to
/// the accent color and shows a pointer on hover, and dims while pressed.
struct ReaderTitleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Title(configuration: configuration)
    }

    private struct Title: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHovering ? Color.accentColor : Color.primary)
                .opacity(configuration.isPressed ? 0.55 : 1)
                .contentShape(Rectangle())
                .onHover { hovering in
                    isHovering = hovering
                    if hovering {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }
                .onDisappear { if isHovering { NSCursor.pop() } }
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Hosts `WindowBreadcrumb` in its own `NSHostingView`, so the toolbar item's
/// SwiftUI content never changes.
///
/// The breadcrumb names the selected article. Hosted inline, every selection change
/// changed the principal item's content, and SwiftUI answered by rebuilding the
/// toolbar's items (`ToolbarBridge.makeStorage`, `NSToolbarView` layout): 12.7% of
/// main-thread samples during ↓ key repeat, and the toolbar share of a switch that
/// clears the selection. The Star, Mark Read and Share items were not the trigger;
/// making them constant changed nothing. In its own hosting view the breadcrumb
/// observes the store itself and only its size reaches the toolbar.
private struct WindowBreadcrumbToolbarHost: NSViewRepresentable {
    let store: ReaderStore

    func makeNSView(context: Context) -> NSHostingView<WindowBreadcrumb> {
        let view = NSHostingView(rootView: WindowBreadcrumb(store: store))
        view.sizingOptions = [.intrinsicContentSize]
        view.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateNSView(_ nsView: NSHostingView<WindowBreadcrumb>, context: Context) {}

    func sizeThatFits(
        _ proposal: ProposedViewSize, nsView: NSHostingView<WindowBreadcrumb>, context: Context
    ) -> CGSize? {
        let ideal = nsView.intrinsicContentSize
        let width = max(0, ideal.width == NSView.noIntrinsicMetric ? 0 : ideal.width)
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: max(0, ideal.height))
    }
}

/// A native, Xcode-jump-bar-style breadcrumb shown at the top of the window
/// (toolbar), reflecting the current location: Source › Feed › Article. The
/// feed segment jumps to that feed.
private struct WindowBreadcrumb: View {
    @Bindable var store: ReaderStore

    @State private var edges = BreadcrumbEdges(leading: false, trailing: false)
    @State private var isHovered = false

    var body: some View {
        if store.isStorageConfigured {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    Text(store.selectedSourceTitle)
                        .foregroundStyle(.secondary)
                        .fixedSize()

                    if let article = store.selectedArticle {
                        if let feed = store.feed(for: article.feedID), store.feedSelection != [article.feedID] {
                            chevron
                            MiddleCrumbSegment(
                                title: feed.displayTitle,
                                icon: store.faviconImage(for: feed),
                                breadcrumbHovered: isHovered
                            ) {
                                store.feedSelection = [feed.id]
                            }
                        }

                        chevron

                        Text(article.title)
                            .foregroundStyle(.primary)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 12)
            }
            .scrollIndicators(.never)
            .font(.callout)
            .frame(maxWidth: 520)
            .onScrollGeometryChange(for: BreadcrumbEdges.self) { geometry in
                let maxOffset = max(0, geometry.contentSize.width - geometry.containerSize.width)
                return BreadcrumbEdges(
                    leading: geometry.contentOffset.x > 1,
                    trailing: geometry.contentOffset.x < maxOffset - 1
                )
            } action: { _, newEdges in
                edges = newEdges
            }
            // Fade only the edge(s) where content is actually clipped, hinting
            // there is more to scroll to.
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: edges.leading ? 0.06 : 0),
                        .init(color: .black, location: edges.trailing ? 0.94 : 1),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .onHover { hovering in
                isHovered = hovering
            }
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.caption2)
            .foregroundStyle(.tertiary)
    }
}

private struct BreadcrumbEdges: Equatable {
    var leading: Bool
    var trailing: Bool
}

/// A middle breadcrumb segment: capped to a max width with a trailing fade
/// when its text is too long, and expanding to its full text (fade removed)
/// while hovered.
private struct MiddleCrumbSegment: View {
    let title: String
    let icon: Image?
    let breadcrumbHovered: Bool
    var action: () -> Void

    private let collapsedMaxWidth: CGFloat = 150
    private let fadeInset: CGFloat = 18

    // Expands when hovered and stays expanded until the pointer leaves the
    // whole breadcrumb (breadcrumbHovered turns false).
    @State private var expanded = false
    @State private var intrinsicWidth: CGFloat = 0

    private var isTruncated: Bool { intrinsicWidth > collapsedMaxWidth + 0.5 }

    var body: some View {
        Button(action: action) {
            content()
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .background(alignment: .leading) {
            content()
                .fixedSize()
                .hidden()
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(key: CrumbWidthKey.self, value: geometry.size.width)
                    }
                )
        }
        .onPreferenceChange(CrumbWidthKey.self) { intrinsicWidth = $0 }
        // The in-flow width is constant (capped when truncated), so expanding
        // never shifts the following segments.
        .frame(maxWidth: isTruncated ? collapsedMaxWidth : nil, alignment: .leading)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: isTruncated ? 0.78 : 1),
                    .init(color: isTruncated ? .clear : .black, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        // On hover, reveal the full text as a floating pill overlaid on top of
        // the following segments — no layout shift. The pill's width unfurls
        // from the collapsed cap to full, with the trailing fade receding as
        // more text is revealed.
        .overlay(alignment: .leading) {
            if isTruncated {
                let full = intrinsicWidth + fadeInset
                let revealWidth = expanded ? full : collapsedMaxWidth
                content()
                    .fixedSize()
                    .foregroundStyle(.secondary)
                    .frame(width: revealWidth, alignment: .leading)
                    .clipped()
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black, location: max(0, (revealWidth - fadeInset) / revealWidth)),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    // Match the toolbar surface so the pill blends in; the
                    // shadow alone lifts it off the bar.
                    .background(.bar, in: Capsule())
                    .shadow(color: .black.opacity(expanded ? 0.22 : 0), radius: 7, y: 1)
                    .offset(x: -8)
                    .opacity(expanded ? 1 : 0)
                    .allowsHitTesting(false)
            }
        }
        .zIndex(expanded ? 1 : 0)
        .onHover { isHovered in
            if isHovered {
                withAnimation(.easeOut(duration: 0.18)) { expanded = true }
            }
        }
        .onChange(of: breadcrumbHovered) { _, hovering in
            if !hovering {
                withAnimation(.easeOut(duration: 0.18)) { expanded = false }
            }
        }
    }

    private func content() -> some View {
        HStack(spacing: 4) {
            if let icon {
                icon
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 13, height: 13)
                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            }
            Text(title)
        }
    }
}

private struct CrumbWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A window-wide in-app browser presented as a bottom sheet (à la the iOS Mail
/// compose sheet): a rounded card that slides up from the bottom of the window,
/// with a grabber, and is dragged down to dismiss.
private struct InAppBrowserPanel: View {
    @Bindable var store: ReaderStore
    let article: Article
    let style: ReaderStyle
    let linkOpensInApp: Bool
    @Binding var dragOffset: CGFloat
    var onClose: () -> Void

    @Environment(\.openURL) private var openURL
    @AppStorage("markReadOnOpen") private var markReadOnOpen = true
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system
    @State private var loadingProgress: Double = 0
    @State private var bottomPull: CGFloat = 0
    @State private var isTranslationOn = false
    @State private var translationInFlight = false

    private var targetLanguage: Locale.Language {
        (appLanguage == .system ? Locale.current : appLanguage.locale).language
    }

    private var targetLanguageName: String {
        // Give the model the script for Chinese so it doesn't guess Simplified vs
        // Traditional; other languages use their plain English name.
        if let script = targetLanguage.script?.identifier {
            if script == "Hans" { return "Simplified Chinese" }
            if script == "Hant" { return "Traditional Chinese" }
        }
        let code = targetLanguage.languageCode?.identifier ?? "en"
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? code
    }

    /// Web-view translation uses Apple Intelligence in place; offer it only when
    /// that's available and the article's language differs from the app's.
    private var canTranslate: Bool {
        guard NaturalTranslator.isAvailable(for: TranslationSettings.readerProvider()),
              let detected = ReaderDetailView.detectLanguage(for: article),
              let target = targetLanguage.languageCode?.identifier else { return false }
        // Compare base languages: the detector returns script-qualified codes
        // (e.g. "zh-Hans") while the target is the bare subtag ("zh"), so an
        // unnormalized compare would offer a pointless same-language translation.
        let detectedBase = Locale.Language(identifier: detected).languageCode?.identifier ?? detected
        return detectedBase != target
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            WebLoadingBar(progress: loadingProgress)
            Divider()
            ArticleWebView(
                url: article.url,
                useReaderMode: store.browserMode == .reader,
                style: style,
                parserEngine: store.browserParser(for: article),
                linkOpensInApp: linkOpensInApp,
                translate: isTranslationOn,
                translationLanguage: targetLanguageName,
                onTranslatingChange: { translationInFlight = $0 },
                onLoadingProgress: { loadingProgress = $0 },
                onOverscroll: { amount in
                    dragOffset = amount
                },
                onOverscrollEnded: { amount in
                    if amount > 140 {
                        onClose()
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) { dragOffset = 0 }
                    }
                },
                onBottomOverscroll: { bottomPull = $0 },
                onBottomOverscrollEnded: handleBottomRelease,
                // The parser that actually drew the page, which is not always the one
                // asked for: it may not have run, or may have found no article and
                // left the previous body up. The menu's check-mark follows this.
                onParserResolved: { store.setBrowserParser($0, for: article) }
            )
            // The parser is deliberately NOT part of this identity. `ArticleWebView`
            // keeps a copy of the page and re-renders from it, so switching engines
            // costs nothing; putting it here would tear the web view down and
            // download the article again.
            .id("\(article.id)|\(store.browserMode.rawValue)|\(style.identity)")
            .overlay(alignment: .bottom) {
                BottomPullAffordance(pull: bottomPull, nextTitle: store.article(after: article.id)?.title)
            }
            .overlay(alignment: .top) {
                if translationInFlight {
                    TranslationBanner()
                }
            }
            .animation(.easeInOut(duration: 0.2), value: translationInFlight)
        }
        .frame(maxWidth: 980)
        .background(Color(nsColor: .windowBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .shadow(color: .black.opacity(0.3), radius: 30, y: 6)
        .padding(.top, 44)
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .offset(y: max(0, dragOffset))
        .task(id: article.id) {
            store.recordRecentlyOpened(articleID: article.id)
            store.retainArticle(id: article.id)
            if markReadOnOpen {
                store.markArticleOpened(articleID: article.id)
            }
        }
    }

    /// Decides what a bottom pull-up did on release: a short pull opens the next
    /// article, a longer pull closes the browser, otherwise it snaps back.
    private func handleBottomRelease(_ amount: CGFloat) {
        if amount >= BottomPullAffordance.closeThreshold {
            onClose()
        } else if amount >= BottomPullAffordance.nextThreshold {
            store.selectNextArticle()
            bottomPull = 0
        } else {
            withAnimation(.easeOut(duration: 0.2)) { bottomPull = 0 }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
                Button { onClose() } label: {
                    Image(systemName: "xmark")
                }
                .keyboardShortcut("w", modifiers: .command)
                .help("Close")

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { store.toggleBrowserMode() }
                } label: {
                    Label(
                        store.browserMode == .reader ? "Reader Mode" : "Original Page",
                        systemImage: store.browserMode == .reader ? "doc.plaintext" : "globe"
                    )
                }
                .help("Switch Reader / Original (⌘⇧F)")

                // Reader mode only: on the original page nothing is parsed, so the
                // control would be inert. Icon-only, like its neighbours.
                if store.browserMode == .reader {
                    Menu {
                        ReaderParserMenuItems(store: store, article: article, surface: .browser)
                    } label: {
                        Image(systemName: "text.viewfinder")
                    }
                    .fixedSize()
                    .help("Choose the article parser")
                    .accessibilityLabel(Text("Article Parser"))
                    .accessibilityValue(Text(store.browserParser(for: article).label))
                }

                Spacer()

                if canTranslate {
                    Button {
                        isTranslationOn.toggle()
                    } label: {
                        Image(systemName: isTranslationOn ? "character.bubble.fill" : "character.bubble")
                    }
                    .help(isTranslationOn ? "Show Original Text" : "Translate")
                }

                ReaderArticleLink(url: article.url) { commandPressed in
                    Label(commandPressed ? "Open in Browser" : "Open Original", systemImage: "safari")
                        .labelStyle(.iconOnly)
                        .help(commandPressed ? "Open in Browser" : "Open Original")
                }

                ShareLink(item: article.url) {
                    Image(systemName: "square.and.arrow.up")
                }
                .help("Share")
            }
            .buttonStyle(.borderless)
        .padding(.top, 22)
        .padding(.bottom, 9)
        .padding(.horizontal, 14)
        .background(.bar)
    }
}

private struct ReaderDetailView: View {
    @Bindable var store: ReaderStore
    @Environment(\.openURL) private var openURL
    @AppStorage("markReadOnOpen") private var markReadOnOpen = true
    @AppStorage("markReadDelaySeconds") private var markReadDelaySeconds = 3
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system
    @AppStorage(ArticleSummarySettings.enabledKey) private var summariesEnabled = false
    @AppStorage(ArticleSummarySettings.automaticKey) private var summariesAutomatic = false
    @AppStorage(ArticleSummarySettings.styleKey) private var summaryStyleRaw = ArticleSummaryStyle.concise.rawValue
    @AppStorage(TranslationSettings.summaryProviderKey) private var summaryProviderRaw = TranslationProvider.appleIntelligence.rawValue
    // Typography settings drive the native reader body (family, size, leading,
    // kern). Observed here so a settings change restyles the open article live.
    @AppStorage("readerFont") private var readerFont = ReaderFont.system
    @AppStorage("readerFontSize") private var readerFontSize = 18
    @AppStorage("readerLineHeight") private var readerLineHeight = 1.7
    @AppStorage("readerLetterSpacing") private var readerLetterSpacing = 0.0

    private var readerTypography: ReaderTypography {
        ReaderTypography(
            font: readerFont,
            fontSize: CGFloat(readerFontSize),
            lineHeightMultiple: readerLineHeight,
            letterSpacingEM: readerLetterSpacing
        )
    }

    // Translation (Apple Intelligence). Rich (contentHTML) articles stream an
    // in-place translation preserving markup; plain-body articles fall back to a
    // whole-body translation.
    //
    // The reader is updated in place across articles (see `readerPushID`), so this
    // state outlives the article. The session keeps it tagged with its article and
    // reads it only for that article: a new article's first body sees a clean
    // reader, not the previous article's translation or summary.
    @State private var session = ReaderArticleSession()
    /// The article the delete confirmation was raised for.
    @State private var pendingDeleteID: Article.ID?
    @State private var summaryRequestedArticleID: String?
    @State private var summaryGenerationID = 0

    private var targetLanguage: Locale.Language {
        (appLanguage == .system ? Locale.current : appLanguage.locale).language
    }

    private var targetLanguageName: String {
        // Give the model the script for Chinese so it doesn't guess Simplified vs
        // Traditional; other languages use their plain English name.
        if let script = targetLanguage.script?.identifier {
            if script == "Hans" { return "Simplified Chinese" }
            if script == "Hant" { return "Traditional Chinese" }
        }
        let code = targetLanguage.languageCode?.identifier ?? "en"
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? code
    }

    /// Offer translation whenever the article's language differs from the target.
    /// Apple Intelligence is used when available; otherwise the button falls back
    /// to the system Translation overlay (so the button matches iOS and never
    /// silently disappears when Apple Intelligence is off/unsupported).
    private func canTranslate(_ article: Article) -> Bool {
        guard let detected = session.detectedLanguage(for: article.id),
              let target = targetLanguage.languageCode?.identifier else { return false }
        let detectedBase = Locale.Language(identifier: detected).languageCode?.identifier ?? detected
        return detectedBase != target
    }

    private static func translationText(for article: Article) -> String {
        ([article.title] + article.bodyParagraphs).joined(separator: "\n\n")
    }

    nonisolated static func detectLanguage(for article: Article) -> String? {
        let sample = (article.bodyParagraphs.prefix(4).joined(separator: " ") + " " + article.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        return recognizer.dominantLanguage?.rawValue
    }

    /// The HTML the reader is actually showing: the reader-mode extraction when
    /// ready, else the feed's own content HTML (nil = plain-paragraph body). The
    /// translator must consume exactly this so its per-block overrides line up
    /// with the rendered blocks.
    private func renderedReaderHTML(for article: Article) -> String? {
        if store.usesReaderContentByDefault, case .ready(let extracted) = store.readerContentState(for: article) {
            return extracted
        }
        return article.contentHTML ?? NativeArticleTranslator.plainBodyHTML(article.bodyParagraphs)
    }

    private func translationActive(_ article: Article) -> Bool {
        if renderedReaderHTML(for: article) != nil {
            return session.translator(for: article.id)?.isActive ?? false
        }
        return session.plainTranslation(for: article.id) != nil
    }

    private func displayTitle(_ article: Article) -> String? {
        if renderedReaderHTML(for: article) != nil {
            guard let translator = session.translator(for: article.id), translator.isActive else { return nil }
            return translator.translatedTitle
        }
        return session.plainTranslation(for: article.id)?.title
    }

    /// Toggles translation, including cancellation while characters are arriving.
    /// Plain RSS bodies use the same native streaming path as extracted HTML.
    private func toggleTranslation(_ article: Article) {
        session.begin(articleID: article.id)
        if let html = renderedReaderHTML(for: article) {
            let translator = session.translator
            if translator.isActive {
                translator.stop()
            } else if NaturalTranslator.isAvailable(for: TranslationSettings.readerProvider()) {
                translator.start(html: html, baseURL: article.url, title: article.title, summary: shouldShowSummary(article) ? article.summary : nil, into: targetLanguageName)
            } else {
                session.setShowingSystemTranslation(true, for: article.id)
            }
            return
        }

        if session.plainTranslation(for: article.id) != nil {
            session.setPlainTranslationShown(false, for: article.id)
            return
        }
        if session.hasPlainTranslation(for: article.id) {
            session.setPlainTranslationShown(true, for: article.id)
            return
        }
        guard NaturalTranslator.isAvailable(for: TranslationSettings.readerProvider()) else {
            session.setShowingSystemTranslation(true, for: article.id)
            return
        }
        let language = targetLanguageName
        let provider = TranslationSettings.readerProvider()
        // Tagged with the article inside the session: a result that returns after
        // the reader moved to another article is dropped, not shown there.
        session.translatePlainBody(articleID: article.id, title: article.title, paragraphs: article.bodyParagraphs) { text in
            try await NaturalTranslator.translate(text, into: language, provider: provider)
        }
    }

    var body: some View {
        #if DEBUG || NOOK_PERFORMANCE_TRACE
        let _ = MainThreadLog.readerBody()
        #endif
        baseContent
    }

    @ViewBuilder
    private var baseContent: some View {
        if !store.isStorageConfigured {
            ContentUnavailableView {
                Label("Set Up iCloud Sync", systemImage: "icloud.and.arrow.up")
            } description: {
                Text("Choose a folder in iCloud Drive and Nook keeps your feeds in sync across your devices.")
            }
        } else if let article = store.readerArticle {
            // The settled selection: held back only while the list selection is
            // key-repeating, so the reader renders where the user stops.
            articleReader(article)
        } else {
            ContentUnavailableView {
                Label("Select an Article", systemImage: "newspaper")
            } description: {
                Text("Choose a story from the article list.")
            }
        }
    }

    /// Whether the last article change moved forward (next). Drives the push
    /// transition direction so previous/next slide the natural way.
    @State private var readerNavForward = true

    /// The reader's identity. It changes only for reader-pane previous/next, whose
    /// push transition needs the old article to leave and the new one to arrive.
    ///
    /// Any other article change updates the reader in place. Keyed by the article,
    /// every change built the whole reader again — its controls, menus, dialogs and
    /// gestures — and that, not the article's text, was the cost: 108 ms a change on
    /// a one-paragraph article (worst 114), 0 in place (readerTTFR 116 → 51). It was
    /// the single long turn left in ↓ key repeat. The subviews that hold per-article
    /// state (summary, `HTMLContentView`, comments) keep their own `.id(article.id)`,
    /// and the scroll position is put back at the top explicitly. The reader's own
    /// translation and summary state lives in `session`, which is read only for the
    /// article it is bound to. The footer's Share menu keeps no id either: rebuilding
    /// its pop-up button alone cost ~35 ms a change. It clears its "copied" checkmark
    /// itself when the article's URL changes; its save sheet blocks the window while
    /// it is open.
    @State private var readerPushID = 0
    @State private var readerScrollPosition = ScrollPosition(edge: .top)

    /// Navigates to the adjacent article with a directional push animation.
    private func navigateReader(forward: Bool) {
        readerNavForward = forward
        withAnimation(.easeInOut(duration: 0.3)) {
            readerPushID &+= 1
            store.readerSelection.passingThrough {
                if forward { store.selectNextArticle() } else { store.selectPreviousArticle() }
            }
        }
    }

    private func articleReader(_ article: Article) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                articleHeader(article)

                if summariesEnabled {
                    let summaryController = session.summary(for: article.id)
                    Group {
                        if let summaryController, let summary = summaryController.summary {
                            ArticleSummaryCard(
                                summary: summary,
                                style: summaryController.style,
                                provider: summaryController.provider
                            )
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        } else {
                            ArticleSummaryActionButton(
                                isLoading: summaryController?.isLoading ?? false,
                                issue: summaryController?.issue
                            ) {
                                requestSummary(for: article)
                            }
                        }
                    }
                    .id(article.id)
                }

                Divider()

                // In-document anchors and their flash are per-document state, so
                // each `HTMLContentView` carries the article's id itself.
                readerBody(article)

                // The page's own discussion, under the article it belongs to. Only
                // legibility extracts it, so an article read with Readability and never
                // re-read simply has no section here.
                if let comments = store.readerComments(for: article) {
                    Divider()
                    ReaderCommentsSection(
                        thread: comments, baseURL: article.url, typography: readerTypography,
                        translator: session.translator(for: article.id), translationLanguage: targetLanguageName)
                    .id(article.id)
                }

                Divider()

                HStack {
                    ReaderArticleLink(url: article.url) { commandPressed in
                        ReaderArticleLinkLabel(title: "Open Original", commandPressed: commandPressed)
                    }

                    ArticleShareMenu(
                        articleURL: article.url,
                        title: article.title,
                        markdown: {
                            session.translator(for: article.id)?.translatedMarkdown
                                ?? store.nativeReaderMarkdown(for: article)
                        }
                    ) { copied in
                        Label("Share", systemImage: copied ? "checkmark" : "square.and.arrow.up")
                    }

                    Spacer()

                    Button(role: .destructive) {
                        pendingDeleteID = article.id
                    } label: {
                        Label("Delete Article", systemImage: "trash")
                    }
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 44)
            .padding(.vertical, 36)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollPosition($readerScrollPosition)
        .onChange(of: article.id, initial: true) { oldID, newID in
            // Hand the per-article state to the new article. Its first body already
            // read the session as empty; this clears what the old article left.
            if session.begin(articleID: newID) {
                summaryRequestedArticleID = nil
            }
            // The confirmation was for the article that just left.
            pendingDeleteID = nil
            // A new article opens at its top, as it did when each article was a new
            // scroll view. Every `scrollTo` is a new request, unequal to the last
            // even for the same edge, so this applies when the binding still reads
            // `.top` from the previous article but an anchor jump moved the view.
            if oldID != newID {
                readerScrollPosition.scrollTo(edge: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .confirmationDialog(
            "Delete this article?",
            isPresented: Binding(
                get: { pendingDeleteID != nil },
                set: { if !$0 { pendingDeleteID = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteID
        ) { articleID in
            // The article the dialog was raised for, not whichever is current now.
            Button("Delete Article", role: .destructive) { store.deleteArticle(articleID: articleID) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It's removed from your list on all your devices. This can't be undone.")
        }
        .overlay(alignment: .top) {
            if renderedReaderHTML(for: article) == nil, session.isTranslating(for: article.id) {
                TranslationBanner()
            }
        }
        .animation(.easeInOut(duration: 0.2), value: SameArticleFlag(articleID: article.id, isOn: session.isTranslating(for: article.id)))
        .translationPresentation(
            isPresented: Binding(
                get: { session.isShowingSystemTranslation(for: article.id) },
                set: { session.setShowingSystemTranslation($0, for: article.id) }
            ),
            text: Self.translationText(for: article)
        )
        .task(id: article.id) {
            store.recordRecentlyOpened(articleID: article.id)
            // The change handler has normally bound the article already; binding
            // here too keeps the language detection below from being dropped.
            if session.begin(articleID: article.id) {
                summaryRequestedArticleID = nil
            }
            // Start reader-mode extraction first so it isn't delayed behind
            // language detection.
            store.ensureReaderContent(for: article)
            // Detect the language off the main actor so the recognizer doesn't
            // run on the transition frame.
            let detected = await Task.detached { Self.detectLanguage(for: article) }.value
            // Re-detected per article so the Translate action is offered only when
            // the language differs from the target.
            if !Task.isCancelled { session.setDetectedLanguage(detected, for: article.id) }
            await markReadAfterDwell(article)
        }
        .task(id: summaryTaskKey(for: article)) {
            if session.begin(articleID: article.id) {
                summaryRequestedArticleID = nil
            }
            let summaryController = session.summary
            let manuallyRequested = summaryRequestedArticleID == article.id
            guard ArticleSummarySettings.shouldGenerate(
                isEnabled: summariesEnabled,
                isAutomatic: summariesAutomatic,
                isManuallyRequested: manuallyRequested
            ) else {
                if !summariesEnabled { summaryController.reset() }
                return
            }
            guard let markdown = summaryMarkdown(for: article) else {
                summaryController.beginLoading()
                return
            }
            await summaryController.load(
                ArticleSummaryRequest(
                    title: article.title,
                    markdown: markdown,
                    style: ArticleSummaryStyle(rawValue: summaryStyleRaw) ?? .concise,
                    provider: TranslationProvider(rawValue: summaryProviderRaw) ?? .appleIntelligence,
                    outputLanguage: targetLanguageName
                )
            )
        }
        // If reader-mode content finishes extracting AFTER translation was turned
        // on, restart the translator against the now-rendered extracted HTML so
        // its per-block overrides line up with what's shown.
        .onChange(of: ReaderContentChange(articleID: article.id, state: store.readerContentState(for: article))) { oldValue, newValue in
            // Only this article's extraction finishing; a different article is a
            // new reader, whose translation the article task has already reset.
            guard oldValue.articleID == newValue.articleID else { return }
            guard let translator = session.translator(for: article.id), translator.isActive,
                  case .ready(let extracted) = newValue.state else { return }
            translator.start(html: extracted, baseURL: article.url, title: article.title, summary: shouldShowSummary(article) ? article.summary : nil, into: targetLanguageName)
        }
        .onChange(of: summariesEnabled) { _, enabled in
            guard !enabled else { return }
            summaryRequestedArticleID = nil
            session.summary.reset()
        }
        // Pull past the bottom for the next article, past the top for the
        // previous one. The web reader keeps its own bottom-only affordance.
        .readerSwipeNavigation(
            nextTitle: store.article(after: article.id)?.title,
            previousTitle: store.article(before: article.id)?.title,
            onNext: { navigateReader(forward: true) },
            onPrevious: { navigateReader(forward: false) }
        )
        // Floated over the article rather than placed in it: the point of the
        // re-parse chip is that what you were reading stays where it was.
        .overlay(alignment: .top) {
            if let reparse = store.reparse(for: article) {
                ReaderReparsingBanner(reparse)
                    .padding(.top, 10)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: SameArticleFlag(articleID: article.id, isOn: store.isReparsing(article)))
        .id(readerPushID)
        .transition(.push(from: readerNavForward ? .bottom : .top))
    }

    /// The article's reader-content state, tagged with the article so a change of
    /// article can be told apart from that article's extraction finishing.
    private struct ReaderContentChange: Equatable {
        let articleID: Article.ID
        let state: ReaderStore.ReaderContentState?
    }

    /// An `.animation(_:value:)` value that changes only when the flag changes for
    /// the same article. With the reader updated in place, opening another article
    /// whose flag differs (one still re-parsing, say) must not animate the article
    /// swap; before, the new article was a new view and nothing animated it.
    private struct SameArticleFlag: Equatable {
        let articleID: Article.ID
        let isOn: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.articleID != rhs.articleID || lhs.isOn == rhs.isOn
        }
    }

    /// Summaries consume exactly the Markdown represented by the visible native
    /// reader. While Reader extraction is still loading there is deliberately no
    /// fallback request: the task reruns when the final visible body is known.
    private func summaryMarkdown(for article: Article) -> String? {
        if store.usesReaderContentByDefault || store.isOfflineSaved(article.id) {
            switch store.readerContentState(for: article) {
            case .ready, .failed, .gone:
                return store.nativeReaderMarkdown(for: article)
            case .loading, .none:
                return nil
            }
        }
        return store.nativeReaderMarkdown(for: article)
    }

    private func summaryTaskKey(for article: Article) -> String {
        let contentState: String
        switch store.readerContentState(for: article) {
        case .ready(let html): contentState = "ready:\(html.hashValue)"
        case .failed: contentState = "failed"
        case .gone: contentState = "gone"
        case .loading: contentState = "loading"
        case .none: contentState = "none"
        }
        return [
            article.id,
            String(summariesEnabled),
            String(summariesAutomatic),
            contentState,
            summariesAutomatic
                ? "\(summaryStyleRaw)|\(summaryProviderRaw)|\(targetLanguageName)"
                : (summaryRequestedArticleID == article.id ? "manual:\(summaryGenerationID)" : "idle"),
        ].joined(separator: "|")
    }

    private func requestSummary(for article: Article) {
        session.begin(articleID: article.id)
        session.summary.reset()
        session.summary.beginLoading()
        summaryRequestedArticleID = article.id
        summaryGenerationID += 1
    }

    /// The reader body: reader-mode-extracted content when the experiment is on,
    /// falling back to the original feed content (with a notice) on failure.
    @ViewBuilder
    private func readerBody(_ article: Article) -> some View {
        // Show the extracted content when the experiment is on OR the user saved
        // this article offline (their explicit choice to keep the full content).
        if store.usesReaderContentByDefault || store.isOfflineSaved(article.id) {
            switch store.readerContentState(for: article) {
            case .ready(let html):
                VStack(alignment: .leading, spacing: 14) {
                    if store.droppedEmbedCount(for: article) > 0 {
                        ReaderDroppedEmbedsNotice(
                            count: store.droppedEmbedCount(for: article),
                            onUseReadability: { store.setReaderParser(.readability, for: article) })
                    }
                    HTMLContentView(html: html, baseURL: article.url, translator: session.translator(for: article.id), typography: readerTypography)
                        .id(article.id)
                }
            case .gone:
                VStack(alignment: .leading, spacing: 16) {
                    ReaderUnavailableNotice(
                        reason: .gone,
                        onRetry: { store.retryReaderContent(for: article) },
                        onDelete: { store.deleteArticle(articleID: article.id) }
                    )
                    originalArticleBody(article)
                }
            case .failed:
                // The page is still there; it just yielded no body. Deleting is
                // not the remedy, so it is not offered — but the other parser
                // might be, and it reads pages this one refuses.
                VStack(alignment: .leading, spacing: 16) {
                    ReaderUnavailableNotice(
                        reason: .notExtracted,
                        otherParser: store.displayedReaderParser(for: article).other,
                        onRetry: { store.retryReaderContent(for: article) },
                        onUseOtherParser: {
                            store.setReaderParser(
                                store.displayedReaderParser(for: article).other, for: article)
                        },
                        onDelete: { store.deleteArticle(articleID: article.id) }
                    )
                    originalArticleBody(article)
                }
            case .loading, .none:
                ReaderLoadingPlaceholder()
            }
        } else {
            originalArticleBody(article)
        }
    }

    /// The article's original feed content (HTML, translated paragraphs, or plain
    /// paragraphs) — the pre-experiment reading surface.
    @ViewBuilder
    private func originalArticleBody(_ article: Article) -> some View {
        if let html = article.contentHTML ?? NativeArticleTranslator.plainBodyHTML(article.bodyParagraphs) {
            HTMLContentView(html: html, baseURL: article.url, translator: session.translator(for: article.id), typography: readerTypography)
                .id(article.id)
        } else if let translation = session.plainTranslation(for: article.id) {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(Array(translation.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                    Text(paragraph)
                        .font(.system(size: readerTypography.bodySize, design: readerTypography.fontDesign))
                        .kerning(readerTypography.kern)
                        .lineSpacing(readerTypography.lineSpacing)
                        .textSelection(.enabled)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(article.bodyParagraphs, id: \.self) { paragraph in
                    Text(paragraph)
                        .font(.system(size: readerTypography.bodySize, design: readerTypography.fontDesign))
                        .kerning(readerTypography.kern)
                        .lineSpacing(readerTypography.lineSpacing)
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// Keeps the article visible while reading, then marks it read only after
    /// the user dwells for the configured delay. Navigating away cancels this
    /// task before the delay elapses, so the article stays unread.
    private func markReadAfterDwell(_ article: Article) async {
        store.retainArticle(id: article.id)
        guard markReadOnOpen else { return }

        do {
            if markReadDelaySeconds > 0 {
                try await Task.sleep(for: .seconds(Double(markReadDelaySeconds)))
            } else {
                await Task.yield()
            }
            store.markArticleOpened(articleID: article.id)
        } catch {
            // Cancelled before the dwell completed — leave it unread.
        }
    }

    /// Hides the standfirst summary when it merely repeats the body, which
    /// happens for feeds that only ship a short description.
    private func shouldShowSummary(_ article: Article) -> Bool {
        let summary = article.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return false }
        let firstParagraph = article.bodyParagraphs.first?.trimmingCharacters(in: .whitespacesAndNewlines)
        return summary != firstParagraph
    }

    /// The feed's name and icon.
    @ViewBuilder
    private func bylineFeed(_ article: Article) -> some View {
        if let feed = store.feed(for: article.feedID) {
            Label {
                Text(feed.displayTitle)
            } icon: {
                if let icon = store.faviconImage(for: feed) {
                    icon
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 14, height: 14)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                } else {
                    Image(systemName: feed.systemImage)
                }
            }
        }
    }

    /// When it was published and how long it takes to read.
    private func bylineMetadata(_ article: Article) -> some View {
        HStack(spacing: 8) {
            Text(article.publishedAt.localized(date: .abbreviated, time: .shortened))
            Text("·")
            ArticleReadingTimeLabel(article: article)
        }
    }

    private func articleHeader(_ article: Article) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Two bounded shapes rather than one unbounded row, and this is not
            // cosmetic. Five text children in an `HStack` with no limit each get a
            // narrow slice when the row cannot fit, and every one of them wraps into
            // its own near-empty column. Measured with `fittingSize`: 15pt tall at
            // 632pt of content width, 45pt at 400, 255pt at 151, and 585-600pt at
            // 120 and below — a floor it never goes under. It sits directly above
            // the title, which is what put half a screen of blank space above the
            // headline. Bounded, the title's y is 65.0pt at all eighteen measured
            // window/inspector configurations instead of running to 710.
            //
            // It moved the article as well. The favicon arrives asynchronously, and
            // when it lands the row re-wraps: parked mid-document, the scroll offset
            // never changed (0.00pt) while the paragraph being read moved by exactly
            // minus the row's height change — ΔdocH == ΔbylineH, to the point.
            //
            // `ViewThatFits` rather than a bare `lineLimit(1)` so the date and the
            // reading time drop to their own line instead of being truncated away;
            // both branches are bounded, so neither can wrap. It is also cheaper than
            // what it replaces: 1.021ms against 1.266ms to build and measure at the
            // width where the old row wrapped worst.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    bylineFeed(article)
                    Text("·")
                    bylineMetadata(article)
                }
                .lineLimit(1)

                VStack(alignment: .leading, spacing: 2) {
                    bylineFeed(article)
                    bylineMetadata(article)
                }
                .lineLimit(1)
            }
            .font(.callout)
            .foregroundStyle(.secondary)

            ReaderArticleLink(url: article.url, openInApp: {
                withAnimation(.easeInOut(duration: 0.3)) {
                    store.presentBrowser(for: article)
                }
            }) { _ in
                ReaderTranslatedTitle(original: article.title,
                                      translated: translationActive(article) ? displayTitle(article) : nil,
                                      translating: session.translator(for: article.id)?.isTitleTranslating ?? false,
                                      size: 26, magazine: false)
                    .id(article.id)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(ReaderTitleButtonStyle())
            .help("Open in Reader — ⌘-click to open in browser")

            if translationActive(article) {
                Group {
                    if TranslationSettings.readerProvider() == .gemini {
                        Label("Translated by Gemini", systemImage: "sparkles")
                    } else {
                        Label("Translated by Apple Intelligence", systemImage: "apple.intelligence")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if shouldShowSummary(article) {
                ReaderTranslatedSummary(original: article.summary, translator: session.translator(for: article.id))
                    .id(article.id)
            }

            HStack(spacing: 10) {
                Button {
                    store.toggleStarred(articleID: article.id)
                } label: {
                    Label(article.isStarred ? "Starred" : "Star", systemImage: article.isStarred ? "star.fill" : "star")
                }

                if canTranslate(article) {
                    Button {
                        toggleTranslation(article)
                    } label: {
                        Label(
                            translationActive(article) ? "Show Original" : "Translate",
                            systemImage: translationActive(article) ? "character.bubble.fill" : "character.bubble"
                        )
                    }
                    .disabled(session.isTranslating(for: article.id) && !translationActive(article))
                }

                Menu {
                    CategoryMenuItems(store: store, article: article)
                } label: {
                    Label("Categories", systemImage: "tag")
                }
                .fixedSize()

                // Only where it can do something: with reader content off and no
                // offline copy, the reader is showing the feed's own body and no
                // parser ran.
                if store.usesReaderContentByDefault || store.isOfflineSaved(article.id) {
                    Button {
                        store.refreshReaderContent(for: article)
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isReparsing(article))
                    .help("Fetch this article's page again and parse it fresh (⌘⇧R)")

                    Menu {
                        ReaderParserMenuItems(store: store, article: article)
                    } label: {
                        Label("Parser", systemImage: "text.viewfinder")
                    }
                    .fixedSize()
                    .help("Re-read this article with the other parser")
                    .accessibilityValue(Text(store.displayedReaderParser(for: article).label))
                }
            }
            .buttonStyle(.bordered)
        }
    }
}

/// A small banner shown while an article translation streams in.
private struct TranslationBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Translating…")
                .font(.callout)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .padding(.top, 12)
    }
}

/// Renders HTML feed content natively via the AppKit text system (no web
/// view), normalizing fonts and colors to match the app.
private struct ArticleInspector: View {
    @Bindable var store: ReaderStore

    var body: some View {
        Form {
            if let article = store.selectedArticle {
                Section("Article") {
                    LabeledContent("Status", value: article.isRead ? String(localized: "Read") : String(localized: "Unread"))
                    LabeledContent("Published", value: article.publishedAt.localized(date: .abbreviated, time: .shortened))
                    LabeledContent("Reading Time") { ArticleReadingTimeLabel(article: article, compact: true) }

                    Toggle("Starred", isOn: store.starredBinding(articleID: article.id))
                    Toggle("Read", isOn: store.readBinding(articleID: article.id))
                }

                Section("Source") {
                    if let feed = store.feed(for: article.feedID) {
                        LabeledContent("Feed", value: feed.displayTitle)
                        LabeledContent("Category", value: feed.category)
                        LabeledContent("Last Refresh", value: feed.lastFetchedAt?.localized(date: .abbreviated, time: .shortened) ?? String(localized: "Never"))
                        Link("Open Site", destination: feed.siteURL)
                        Link("Open Feed", destination: feed.feedURL)
                    }

                    Link("Open Article", destination: article.url)
                }
            } else {
                ContentUnavailableView("No Article", systemImage: "info.circle")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AddFeedSheet: View {
    var folders: [String]
    var onAdd: (String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var feedURL = ""
    @State private var folderChoice: FolderChoice = .topLevel
    @State private var newFolderName = ""
    @State private var isSubmitting = false
    @State private var submissionError: String?
    @FocusState private var isFocused: Bool

    private enum FolderChoice: Hashable {
        case topLevel
        case existing(String)
        case newFolder
    }

    private var trimmedFeedURL: String {
        feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedNewFolderName: String {
        newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedFolder: String {
        switch folderChoice {
        case .topLevel:
            return ""
        case .existing(let folder):
            return folder
        case .newFolder:
            return trimmedNewFolderName
        }
    }

    private var canSubmit: Bool {
        !trimmedFeedURL.isEmpty
            && !isSubmitting
            && (folderChoice != .newFolder || !trimmedNewFolderName.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Add Feed")
                    .font(.title2)
                    .fontWeight(.semibold)
                Text("Paste an RSS or Atom feed URL, or a website address. Nook will check it before closing.")
                    .foregroundStyle(.secondary)
            }

            TextField("https://example.com/feed.xml", text: $feedURL)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .disabled(isSubmitting)

            VStack(alignment: .leading, spacing: 8) {
                Text("Folder")
                    .font(.callout.weight(.semibold))
                Picker("Folder", selection: $folderChoice) {
                    Text("Top Level").tag(FolderChoice.topLevel)
                    ForEach(folders, id: \.self) { folder in
                        Text(folder).tag(FolderChoice.existing(folder))
                    }
                    Text("New Folder…").tag(FolderChoice.newFolder)
                }
                .labelsHidden()
                .pickerStyle(.menu)

                if folderChoice == .newFolder {
                    TextField("Folder Name", text: $newFolderName)
                        .textFieldStyle(.roundedBorder)
                }
            }

            Group {
                if isSubmitting {
                    Label {
                        Text("Checking RSS/Atom feed…")
                    } icon: {
                        ProgressView()
                    }
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.secondary)
                } else if let submissionError {
                    Label {
                        Text(submissionError)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.red)
                } else {
                    Text("Nook will only close after it finds a valid feed.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            .frame(minHeight: 22, alignment: .leading)

            HStack {
                Spacer()

                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button {
                    addFeed()
                } label: {
                    if isSubmitting {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Checking…")
                        }
                    } else {
                        Text("Add")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }
        .padding(24)
        .frame(width: 440)
        .task { isFocused = true }
        .onChange(of: feedURL) { _, _ in
            if submissionError != nil { submissionError = nil }
        }
        .onChange(of: folderChoice) { _, _ in
            if submissionError != nil { submissionError = nil }
        }
        .onChange(of: newFolderName) { _, _ in
            if submissionError != nil { submissionError = nil }
        }
    }

    private func addFeed() {
        guard canSubmit else { return }
        let feedURL = trimmedFeedURL
        let folder = selectedFolder
        isSubmitting = true
        submissionError = nil

        Task {
            do {
                try await onAdd(feedURL, folder)
                await MainActor.run {
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    submissionError = error.localizedDescription
                    isSubmitting = false
                }
            }
        }
    }
}

private struct OPMLImportRequest: Identifiable {
    let id = UUID()
    let feeds: [OPMLFeed]
}

/// A native import preview: pick which OPML feeds to bring in before merging.
/// Styled to match the main window (inset list + sections) rather than the
/// grouped Settings form.
/// The OPML-import progress banner as its own leaf view. Reads
/// `store.importProgress` HERE and nowhere else, so a per-feed progress tick
/// invalidates only this banner, not the split view. When idle the observable is
/// `nil`, the `ZStack` has no child and lays out at 0×0, so the top
/// `.safeAreaInset` adds no inset. A content-hugging Liquid Glass pill (macOS
/// deploys to 26, so no availability gate is needed) matching the iOS banner's
/// look: a determinate accent ring around a tray glyph, a label, and a
/// monospaced "N/M" count.
private struct ImportProgressBanner: View {
    let store: ReaderStore

    private static let accent = PlusTheme.accent

    var body: some View {
        let progress = store.importProgress
        let isActive = progress != nil

        ZStack {
            if let progress {
                pill(completed: progress.completed, total: progress.total)
                    .transition(
                        .move(edge: .top)
                            .combined(with: .scale(scale: 0.9, anchor: .top))
                            .combined(with: .opacity)
                    )
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: isActive)
    }

    private func pill(completed: Int, total: Int) -> some View {
        let fraction = total > 0 ? Double(completed) / Double(total) : 0
        return GlassEffectContainer {
            HStack(spacing: 10) {
                ImportRing(fraction: fraction, tint: Self.accent)
                Text("Importing feeds")
                    .font(.subheadline.weight(.medium))
                Text("\(completed)/\(total)")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glassEffect(.regular.tint(Self.accent.opacity(0.14)), in: .capsule)
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Importing feeds"))
        .accessibilityValue(Text("\(completed) of \(total)"))
    }
}

/// A determinate accent ring around a small tray glyph — the progress readout and
/// the app's import mark in one compact element. Hand-drawn because the built-in
/// circular `ProgressView` style is indeterminate.
private struct ImportRing: View {
    var fraction: Double
    var tint: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.14), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.03, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.25), value: fraction)
            Image(systemName: "tray.and.arrow.down.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
        }
        .frame(width: 22, height: 22)
    }
}

/// A multi-select sheet for deleting several folders at once. The sidebar's
/// folder headers aren't List-selectable rows (the sidebar `List` selects feeds),
/// so bulk folder deletion lives here: a native multi-select list of folders with
/// their feed counts, and one confirmed delete for the whole selection.
private struct FolderManagementView: View {
    let store: ReaderStore
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<String> = []
    @State private var isConfirming = false

    var body: some View {
        NavigationStack {
            List(selection: $selection) {
                ForEach(store.feedFolders, id: \.self) { folder in
                    HStack {
                        Label(folder, systemImage: "folder")
                        Spacer()
                        Text(store.feeds(inFolder: folder).count, format: .number)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .tag(folder)
                }
            }
            .navigationTitle("Delete Folders")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Delete", role: .destructive) { isConfirming = true }
                        .disabled(selection.isEmpty)
                }
            }
            .confirmationDialog(
                selection.count == 1 ? "Delete 1 folder?" : "Delete \(selection.count) folders?",
                isPresented: $isConfirming,
                titleVisibility: .visible
            ) {
                Button("Delete Selected Folders", role: .destructive) {
                    store.removeFolders(Array(selection))
                    selection = []
                    if store.feedFolders.isEmpty { dismiss() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The selected folders and every feed inside them will be removed.")
            }
        }
        .frame(minWidth: 380, minHeight: 360)
    }
}

private struct OPMLImportView: View {
    let feeds: [OPMLFeed]
    let existingKeys: Set<String>
    var onImport: ([OPMLFeed]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<OPMLFeed.ID>
    @State private var icons: [OPMLFeed.ID: NSImage] = [:]
    private let faviconService = FaviconService()

    init(feeds: [OPMLFeed], existingKeys: Set<String>, onImport: @escaping ([OPMLFeed]) -> Void) {
        self.feeds = feeds
        self.existingKeys = existingKeys
        self.onImport = onImport
        // Default to the feeds that are not already subscribed.
        let isNew: (OPMLFeed) -> Bool = { feed in
            !(existingKeys.contains(feed.feedURL.feedIdentityKey)
                || (feed.siteURL.map { existingKeys.contains($0.feedIdentityKey) } ?? false))
        }
        _selection = State(initialValue: Set(feeds.filter(isNew).map(\.id)))
    }

    private func isExisting(_ feed: OPMLFeed) -> Bool {
        existingKeys.contains(feed.feedURL.feedIdentityKey)
            || (feed.siteURL.map { existingKeys.contains($0.feedIdentityKey) } ?? false)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            List {
                ForEach(groupedFeeds, id: \.category) { group in
                    Section(group.category ?? String(localized: "Ungrouped")) {
                        ForEach(group.feeds) { feed in
                            feedRow(feed)
                        }
                    }
                }
            }
            .listStyle(.inset)

            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 520, idealHeight: 640)
        .task {
            await loadIcons()
        }
    }

    /// Temporarily fetches site favicons just for the preview list (not cached
    /// to the sync folder; that happens when a feed is actually imported).
    private func loadIcons() async {
        await withTaskGroup(of: (OPMLFeed.ID, Data?).self) { group in
            for feed in feeds {
                let iconURL = feed.siteURL ?? feed.feedURL
                group.addTask {
                    (feed.id, await faviconService.fetchFavicon(for: iconURL))
                }
            }
            for await (id, data) in group {
                if let data, let image = NSImage(data: data) {
                    icons[id] = image
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import Feeds")
                    .font(.headline)
                Text("Choose which feeds to import.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(allSelected ? "Deselect All" : "Select All") {
                selection = allSelected ? [] : Set(feeds.map(\.id))
            }
        }
        .padding(16)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("\(selection.count) selected")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()

            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)

            Button("Import \(selection.count) Feeds") {
                onImport(feeds.filter { selection.contains($0.id) })
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(selection.isEmpty)
        }
        .padding(16)
        .background(.bar)
    }

    private var allSelected: Bool { selection.count == feeds.count }

    private var groupedFeeds: [(category: String?, feeds: [OPMLFeed])] {
        var order: [String?] = []
        var map: [String?: [OPMLFeed]] = [:]
        for feed in feeds {
            if map[feed.category] == nil { order.append(feed.category) }
            map[feed.category, default: []].append(feed)
        }
        return order.map { (category: $0, feeds: map[$0] ?? []) }
    }

    private func feedRow(_ feed: OPMLFeed) -> some View {
        Toggle(isOn: binding(for: feed)) {
            HStack(spacing: 8) {
                Group {
                    if let icon = icons[feed.id] {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                    } else {
                        Image(systemName: "globe")
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(feed.title)
                            .lineLimit(1)
                        if isExisting(feed) {
                            Text("Already added")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    Text(feed.feedURL.absoluteString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func binding(for feed: OPMLFeed) -> Binding<Bool> {
        Binding {
            selection.contains(feed.id)
        } set: { isOn in
            if isOn { selection.insert(feed.id) } else { selection.remove(feed.id) }
        }
    }
}

/// The app's preferences window, laid out as a standard macOS multi-tab
/// Settings scene with grouped forms that match the main window's styling.
/// The panes of the Settings window's sidebar. Related tabs are consolidated:
/// Reading holds reading + reader typography, Organize holds Article Rules +
/// Filters. Rendered as a native `NavigationSplitView` source list + detail Form.
private enum SettingsPane: String, CaseIterable, Identifiable {
    case general, reading, feeds, organize, offline, plus, experimental, about
    var id: Self { self }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .reading: String(localized: "Reading")
        case .feeds: String(localized: "Feeds")
        case .organize: String(localized: "Organize")
        case .offline: String(localized: "Offline")
        case .plus: String(localized: "Publishing")
        case .experimental: String(localized: "Experimental")
        case .about: String(localized: "About")
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .reading: "book"
        case .feeds: "dot.radiowaves.up.forward"
        case .organize: "tag"
        case .offline: "arrow.down.circle"
        case .plus: "square.and.pencil"
        case .experimental: "flask"
        case .about: "info.circle"
        }
    }
}

/// The Settings window: a macOS System-Settings-style source list of panes + a
/// detail Form, so many settings groups stay tidy without a crowded tab bar.
///
/// A fixed `List(.sidebar)` + `Divider` + detail — deliberately NOT a
/// `NavigationSplitView`: inside the Settings scene the split view added a
/// sidebar-collapse toggle (unwanted) and drew the sidebar up under the window's
/// traffic lights. This layout keeps the source-list look while sitting cleanly
/// below the title bar with no collapse control.
struct ReaderSettingsView: View {
    @State private var pane: SettingsPane? = .general

    var body: some View {
        HStack(spacing: 0) {
            List(SettingsPane.allCases, selection: $pane) { pane in
                Label(pane.title, systemImage: pane.systemImage)
            }
            .listStyle(.sidebar)
            .frame(width: 200)

            Divider()

            detail(for: pane ?? .general)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 760, height: 520)
    }

    @ViewBuilder
    private func detail(for pane: SettingsPane) -> some View {
        switch pane {
        case .general: settingsForm { GeneralSettingsSections() }
        case .reading: settingsForm { ReadingSettingsSections(); ReaderSettingsSections() }
        case .feeds: settingsForm { FeedsSettingsSections() }
        case .organize: settingsForm { ArticleRulesSettingsSections(); FiltersSettingsSections() }
        case .offline: settingsForm { OfflineSettingsSections() }
        case .plus: PlusSettingsScreenContent { rows in settingsForm { rows } }
        case .experimental: settingsForm { ExperimentalSettingsSections() }
        case .about: AboutSettingsPane()
        }
    }

    @ViewBuilder
    private func settingsForm<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form { content() }.formStyle(.grouped)
    }
}

struct ArticleRulesSettingsSections: View {
    var body: some View {
        Section("Article Rules") {
            ArticleRulesSettingsContent(store: .shared)
        }
    }
}

struct OfflineSettingsSections: View {
    var body: some View {
        Section("Offline Reading") {
            OfflineSettingsContent(store: .shared)
        }
    }
}

struct FiltersSettingsSections: View {
    @AppStorage(ReaderStore.filterGuideSeenKey) private var filterGuideSeen = false
    @State private var showGuide = false

    var body: some View {
        Section("Filters") {
            FilterSettingsContent(store: .shared, onShowGuide: { showGuide = true })
        }
        .sheet(isPresented: $showGuide) {
            FilterGuideView(onDone: { showGuide = false })
        }
        // Show the tutorial once, the first time the user opens the Organize pane.
        .onAppear {
            guard !filterGuideSeen else { return }
            filterGuideSeen = true
            showGuide = true
        }
    }
}

struct ExperimentalSettingsSections: View {
    var magazine = false
    @AppStorage(ReaderStore.readerContentByDefaultKey) private var readerContentByDefault = true
    @AppStorage(ReaderStore.translateListTitlesKey) private var translateListTitles = false
    @AppStorage(ReaderStore.coherentArticleTranslationKey) private var coherentArticleTranslation = false
    @State private var confirmingClearTranslationCache = false
    @State private var showingAppReset = false

    var body: some View {
        Section("Translation Engine") {
            TranslationEngineSettingsContent()
        }

        Section("Reader View") {
            Toggle("Show reader view content by default", isOn: $readerContentByDefault)
            Text("Fetches the full article and shows its Reader-view content in the native reader instead of the feed's summary. Turn off to read the original feed content. If Reader view can't be loaded, the original content is shown with a notice.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle("Coherent long-article translation", isOn: $coherentArticleTranslation)
            Text("When translating a full article, keeps the previous paragraph in context so the translation reads more consistently across a long piece. Experimental — it falls back to the standard paragraph-by-paragraph translation whenever needed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("Article List") {
            Toggle(isOn: $translateListTitles) {
                if magazine { Text("Translate titles and previews") }
                else { Text("Translate titles in the list") }
            }
            (magazine
                ? Text("Magazine titles and previews use the selected article list translation engine. Only stories that stay in view are translated, and results are cached. Text already in your language stays unchanged.")
                : Text("Titles of the stories on screen are translated into your language with Apple Intelligence, shown beneath the original. Only titles that stay in view are translated, and results are cached. Titles already in your language are left as-is."))
                .font(.caption)
                .foregroundStyle(.secondary)

            LabeledContent("Translation Cache") {
                Button("Clear Translation Cache", role: .destructive) {
                    confirmingClearTranslationCache = true
                }
            }
        }

        Section("Reset Nook") {
            LabeledContent("Local App Data") {
                Button("Reset Nook…", role: .destructive) {
                    showingAppReset = true
                }
            }

            Text("Removes this Mac's settings, sync folder connection, offline articles, and caches. Files in your sync folder are never changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showingAppReset) {
            AppResetSheet()
        }
        // Attach to a single concrete Section (not the whole group) so there's
        // one presentation anchor, not one per section.
        .confirmationDialog(
            "Clear Translation Cache",
            isPresented: $confirmingClearTranslationCache
        ) {
            Button("Clear Translation Cache", role: .destructive) {
                ListTitleTranslator.shared.clearCache()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes all saved title translations on this device. Titles are translated again as you view them.")
        }
    }
}

private struct AppResetSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var preservesGeminiCredential = false
    @State private var preservesWebSessions = false
    @State private var confirmingReset = false
    @State private var isResetting = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.counterclockwise.circle")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Reset Nook")
                        .font(.title2.weight(.semibold))
                    Text("Start this app again with clean local data.")
                        .foregroundStyle(.secondary)
                }
            }

            GroupBox("Always Removed") {
                VStack(alignment: .leading, spacing: 7) {
                    Label("Sync folder connection and app settings", systemImage: "folder.badge.minus")
                    Label("Offline articles and translation caches", systemImage: "externaldrive.badge.xmark")
                    Label("Local database and network caches", systemImage: "cylinder.split.1x2")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            GroupBox("Keep Sign-In Data") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Keep Gemini API key", isOn: $preservesGeminiCredential)
                    Toggle("Keep website login sessions", isOn: $preservesWebSessions)
                    Text("Both are deleted by default. Select only the sign-in data you want to keep.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            Label(
                "Your sync folder and every file inside it stay untouched. Reconnecting the same folder restores its synced feeds and reading state.",
                systemImage: "checkmark.shield"
            )
            .font(.callout)
            .foregroundStyle(.secondary)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isResetting)

                Button(role: .destructive) {
                    confirmingReset = true
                } label: {
                    if isResetting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Reset and Relaunch")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isResetting)
            }
        }
        .padding(24)
        .frame(width: 500)
        .interactiveDismissDisabled(isResetting)
        .confirmationDialog(
            "Reset Nook and Relaunch?",
            isPresented: $confirmingReset
        ) {
            Button("Reset and Relaunch", role: .destructive) {
                performReset()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Local settings and downloaded data can't be recovered. Your sync folder will not be changed.")
        }
    }

    private func performReset() {
        errorMessage = nil
        isResetting = true
        let options = LocalAppResetOptions(
            preservesGeminiCredential: preservesGeminiCredential,
            preservesWebSessions: preservesWebSessions
        )
        Task {
            do {
                try await AppResetCoordinator.reset(options: options)
            } catch {
                errorMessage = error.localizedDescription
                isResetting = false
            }
        }
    }
}

struct GeneralSettingsSections: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(MacLayoutPreference.layoutKey) private var layoutRaw = MacLayoutMode.classic.rawValue
    @AppStorage(AppLanguage.storageKey) private var appLanguage = AppLanguage.system
    @AppStorage("showUnreadBadge") private var showUnreadBadge = true
    @Bindable private var updateController = UpdateController.shared

    var body: some View {
        Section("Layout") {
            LabeledContent("Current layout", value: layoutRaw == MacLayoutMode.magazine.rawValue ? "Magazine (Beta)" : "Classic")
            Button("Customize appearance") {
                LayoutSelectionCoordinator.shared.beginAppearanceEditing()
                openWindow(id: "main")
                dismissWindow(id: "settings")
            }
        }
        Section("Language") {
            Picker("Language", selection: $appLanguage) {
                ForEach(AppLanguage.allCases) { language in
                    Text(language.label).tag(language)
                }
            }
            .onChange(of: appLanguage) { _, newValue in
                AppLanguage.apply(newValue)
            }

            if appLanguage != AppLanguage.launchLanguage {
                LabeledContent {
                    Button("Relaunch") { AppLanguage.relaunch() }
                } label: {
                    Text("Restart Nook to apply the language change.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }

        Section("App Icon") {
            Toggle("Show unread count on app icon", isOn: $showUnreadBadge)
        }

        Section("Software Update") {
            Toggle("Automatically check for updates", isOn: $updateController.automaticallyChecksForUpdates)
            LabeledContent {
                Button("Check Now") { updateController.checkForUpdates() }
            } label: {
                Text("Nook checks quietly in the background and shows a notice in the sidebar when an update is ready.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct ReadingSettingsSections: View {
    @AppStorage("markReadOnOpen") private var markReadOnOpen = true
    @AppStorage("markReadDelaySeconds") private var markReadDelaySeconds = 3
    @AppStorage("readerViewMode") private var readerViewMode = ReaderViewMode.reader
    @AppStorage("readerLinkBehavior") private var readerLinkBehavior = ReaderLinkBehavior.inApp

    var body: some View {
        Section("Reading") {
            Toggle("Mark articles as read when opened", isOn: $markReadOnOpen)
            Stepper("Mark as read after \(markReadDelaySeconds) seconds", value: $markReadDelaySeconds, in: 0...30)
                .disabled(!markReadOnOpen)
        }

        // Its own Section, not a row under In-App Browser: the parser decides what
        // the built-in reader shows as much as what the browser's reader mode shows.
        Section("Article Parser") {
            ReaderParserSettingsContent()
        }

        Section("In-App Browser") {
            Picker("In-App Browser", selection: $readerViewMode) {
                ForEach(ReaderViewMode.allCases) { Text($0.label).tag($0) }
            }
            Picker("Links Open", selection: $readerLinkBehavior) {
                ForEach(ReaderLinkBehavior.allCases) { Text($0.label).tag($0) }
            }
        }

        Section("AI Summary") {
            ArticleSummarySettingsContent()
        }
    }
}

struct ReaderSettingsSections: View {
    @AppStorage("readerFont") private var readerFont = ReaderFont.system
    @AppStorage("readerFontSize") private var readerFontSize = 18
    @AppStorage("readerLineHeight") private var readerLineHeight = 1.7
    @AppStorage("readerLetterSpacing") private var readerLetterSpacing = 0.0
    @AppStorage("readerBackgroundOption") private var readerBackgroundOption = ReaderColorOption.automatic
    @AppStorage("readerBackgroundHex") private var readerBackgroundHex = "#FFFFFF"
    @AppStorage("readerTextOption") private var readerTextOption = ReaderColorOption.automatic
    @AppStorage("readerTextHex") private var readerTextHex = "#1A1A1A"

    private var backgroundColor: Binding<Color> {
        Binding { Color(hex: readerBackgroundHex) } set: { readerBackgroundHex = $0.hexString }
    }
    private var textColor: Binding<Color> {
        Binding { Color(hex: readerTextHex) } set: { readerTextHex = $0.hexString }
    }

    private var previewTypography: ReaderTypography {
        ReaderTypography(
            font: readerFont,
            fontSize: CGFloat(readerFontSize),
            lineHeightMultiple: readerLineHeight,
            letterSpacingEM: readerLetterSpacing
        )
    }

    var body: some View {
        Section {
            ReaderTypographyPreview(previewTypography)
            Picker("Font", selection: $readerFont) {
                ForEach(ReaderFont.allCases) { Text($0.label).tag($0) }
            }
            Stepper("Font Size: \(readerFontSize)", value: $readerFontSize, in: 12...28)
            Stepper("Line Spacing: \(String(format: "%.1f", readerLineHeight))", value: $readerLineHeight, in: 1.2...2.4, step: 0.1)
            Stepper("Letter Spacing: \(String(format: "%.2f", readerLetterSpacing))", value: $readerLetterSpacing, in: -0.02...0.15, step: 0.01)
        } header: {
            Text("Typography")
        } footer: {
            Text("Typography applies to the built-in article reader and to reader mode in the browser.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("Colors") {
            Picker("Background", selection: $readerBackgroundOption) {
                ForEach(ReaderColorOption.allCases) { Text($0.label).tag($0) }
            }
            if readerBackgroundOption == .custom {
                ColorPicker("Background Color", selection: backgroundColor, supportsOpacity: false)
            }
            Picker("Text", selection: $readerTextOption) {
                ForEach(ReaderColorOption.allCases) { Text($0.label).tag($0) }
            }
            if readerTextOption == .custom {
                ColorPicker("Text Color", selection: textColor, supportsOpacity: false)
            }
        }
    }
}

struct FeedsSettingsSections: View {
    @Bindable private var store = ReaderStore.shared
    @AppStorage("autoRefreshEnabled") private var autoRefreshEnabled = true
    @AppStorage("refreshIntervalMinutes") private var refreshIntervalMinutes = 30
    @AppStorage(ReaderStore.resolveMissingDatesKey) private var resolveMissingDates = true
    @AppStorage(NewArticleNotifier.enabledKey) private var newArticleNotifications = false
    @AppStorage(ReaderStorage.displayPathDefaultsKey) private var syncFolderDisplayPath = ""

    private var sortedFeeds: [Feed] {
        store.feeds.sorted {
            $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    var body: some View {
        Section {
            Toggle("Refresh feeds automatically", isOn: $autoRefreshEnabled)
            Stepper("Refresh every \(refreshIntervalMinutes) minutes", value: $refreshIntervalMinutes, in: 5...240, step: 5)
                .disabled(!autoRefreshEnabled)
            Toggle("Notify me about new articles", isOn: $newArticleNotifications)
                .disabled(!autoRefreshEnabled)
                .onChange(of: newArticleNotifications) { _, enabled in
                    if enabled {
                        Task { await NewArticleNotifier.requestAuthorizationIfNeeded() }
                    }
                }
            Toggle("Fill in missing article dates", isOn: $resolveMissingDates)
        } header: {
            Text("Feeds")
        } footer: {
            Text("Some feeds omit each article's date. When enabled, Nook reads the real date from the article's page (once per article).")
        }

        Section {
            if sortedFeeds.isEmpty {
                Text("No feeds yet. Add feeds from the main window.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sortedFeeds) { feed in
                    Picker(selection: viewModeBinding(for: feed)) {
                        Text("Default").tag(ReaderViewMode?.none)
                        Text(ReaderViewMode.reader.label).tag(ReaderViewMode?.some(.reader))
                        Text(ReaderViewMode.original.label).tag(ReaderViewMode?.some(.original))
                    } label: {
                        Text(feed.displayTitle).lineLimit(1)
                    }
                }
            }
        } header: {
            Text("Reading View")
        } footer: {
            Text("Choose how each feed's articles open in the web view. “Default” follows the reader typography settings.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section {
            LabeledContent("Sync Folder", value: syncFolderDisplayPath.isEmpty ? String(localized: "Not selected") : syncFolderDisplayPath)
        } header: {
            Text("Storage")
        } footer: {
            Text("Nook keeps your feeds in a folder in iCloud Drive so they stay in sync across your devices.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func viewModeBinding(for feed: Feed) -> Binding<ReaderViewMode?> {
        Binding(
            get: { store.feed(for: feed.id)?.preferredViewMode },
            set: { store.setPreferredViewMode($0, feedIDs: [feed.id]) }
        )
    }
}

struct AboutSettingsPane: View {
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0" }
    private var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1" }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 96, height: 96)

                Text("Nook")
                    .font(.title)
                    .fontWeight(.semibold)

                Text("A native RSS reader for macOS.")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Text("Version \(version) (\(build))")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                Button {
                    FeedbackMailer.compose()
                } label: {
                    Label("Send Feedback…", systemImage: "envelope")
                }
                .controlSize(.large)

                Text("Report a bug, request a feature, or share an idea with the developer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Link(destination: URL(string: "https://github.com/nooker-app/nook")!) {
                    Label {
                        Text(verbatim: "GitHub")
                    } icon: {
                        Image("GitHubMark").renderingMode(.template)
                    }
                }
                .buttonStyle(.link)
                .padding(.top, 4)
            }
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 40)
    }
}

/// Opens the user's default mail app with a pre-filled feedback message
/// addressed to the developer. Subject/body follow the app's current language.
enum FeedbackMailer {
    static let recipient = "rationlunas@gmail.com"

    @MainActor
    static func compose() {
        guard let url = mailtoURL() else { return }
        NSWorkspace.shared.open(url)
    }

    private static func mailtoURL() -> URL? {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"

        let subject = String(localized: "Nook Feedback")
        let intro = String(localized: "Please describe your bug report, feature request, or idea below. Screenshots are welcome.")
        let prompts = String(localized: "• What were you trying to do?\n\n• What actually happened?\n\n• What did you expect instead?")
        let diagnosticsHeader = String(localized: "— Diagnostics (helps with troubleshooting; feel free to delete) —")
        let diagnostics = String(localized: "Nook \(version) (\(build)) · macOS \(osString)")
        let body = "\(intro)\n\n\(prompts)\n\n\n\(diagnosticsHeader)\n\(diagnostics)"

        // Encode everything except the mailto delimiters we add ourselves so
        // newlines become %0A and spaces %20 the way mail clients expect.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&?=+")
        let encodedSubject = subject.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let encodedBody = body.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: "mailto:\(recipient)?subject=\(encodedSubject)&body=\(encodedBody)")
    }
}

struct ReaderCommandActions {
    var refreshAll: @MainActor () -> Void
    var markSelectedRead: @MainActor () -> Void
    var toggleSelectedStarred: @MainActor () -> Void
    var selectNextArticle: @MainActor () -> Void
    var selectPreviousArticle: @MainActor () -> Void
    var toggleReaderMode: @MainActor () -> Void
    /// Re-reads the selected article with the parser it is not using. Nil when
    /// nothing is selected, which disables the menu item rather than making it do
    /// nothing.
    var switchArticleParser: (@MainActor () -> Void)?
    /// The parser the selected article is being read with, for the menu item's own
    /// wording — "Read with Readability" says what will happen; "Switch Parser"
    /// makes you try it to find out.
    var otherArticleParser: ReaderParserEngine?
    /// Fetches the selected article's page again and parses it fresh. Nil when there is
    /// nothing selected, or nothing a parser produced to replace.
    var refreshArticle: (@MainActor () -> Void)?
}

private struct ReaderCommandActionsKey: FocusedValueKey {
    typealias Value = ReaderCommandActions
}

extension FocusedValues {
    var readerCommandActions: ReaderCommandActions? {
        get { self[ReaderCommandActionsKey.self] }
        set { self[ReaderCommandActionsKey.self] = newValue }
    }
}

struct ReaderAppCommands: Commands {
    @FocusedValue(\.readerCommandActions) private var actions

    private var otherParserTitle: String {
        guard let other = actions?.otherArticleParser else {
            return String(localized: "Read with the Other Parser")
        }
        return String(localized: "Read with \(other.label)")
    }

    var body: some Commands {
        CommandMenu("Feeds") {
            Button("Refresh All") {
                actions?.refreshAll()
            }
            .keyboardShortcut("r", modifiers: [.command])
            .disabled(actions == nil)

            Divider()

            Button("Mark Selected as Read") {
                actions?.markSelectedRead()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(actions == nil)

            Button("Star Selected") {
                actions?.toggleSelectedStarred()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(actions == nil)

            Divider()

            Button("Next Article") {
                actions?.selectNextArticle()
            }
            .keyboardShortcut(.downArrow, modifiers: [.command])
            .disabled(actions == nil)

            Button("Previous Article") {
                actions?.selectPreviousArticle()
            }
            .keyboardShortcut(.upArrow, modifiers: [.command])
            .disabled(actions == nil)

            Divider()

            Button("Switch Reader / Original") {
                actions?.toggleReaderMode()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(actions == nil)

            Button("Refresh Article") {
                actions?.refreshArticle?()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(actions?.refreshArticle == nil)

            // Named after what it does — the other parser, spelled out — because a
            // menu item called "Switch Parser" can only be understood by using it.
            Button(otherParserTitle) {
                actions?.switchArticleParser?()
            }
            // ⌥ rather than ⇧: ⌘⇧P is Page Setup by macOS convention, and taking a
            // reserved shortcut for an app-specific action is how a menu surprises
            // someone.
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(actions?.switchArticleParser == nil)
        }

        CommandGroup(after: .help) {
            Button("Send Feedback…") { FeedbackMailer.compose() }
            #if NOOK_PERFORMANCE_TRACE
            Divider()
            Button("Mark Performance Issue") { MainThreadLog.markIssue() }
                .keyboardShortcut("l", modifiers: [.command, .option, .shift])
            Button("Show Performance Log") { MainThreadLog.showLog() }
            #endif
        }
    }
}

#Preview {
    ContentView()
}
