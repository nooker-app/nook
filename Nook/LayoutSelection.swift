import AppKit
import NookKit
import Observation
import SwiftUI

/// Observe the app's inherited system appearance separately from the window's
/// preference. SwiftUI can retain the last scheme when a preference becomes nil.
@MainActor @Observable
final class SystemWindowAppearance {
    static let shared = SystemWindowAppearance()
    private(set) var colorScheme: ColorScheme
    @ObservationIgnored private var observation: NSKeyValueObservation?

    private init() {
        colorScheme = Self.currentScheme
        observation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.colorScheme = Self.currentScheme }
        }
    }

    private static var currentScheme: ColorScheme {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

@MainActor @Observable
final class LayoutSelectionCoordinator {
    static let shared = LayoutSelectionCoordinator()
    private let preference: MacLayoutPreference
    let appearance: MacAppearancePreference
    let appearanceTour: MacAppearanceTour
    var layout: MacLayoutMode { appearance.values.layout }
    var showsAppearancePanel = false
    var showsIntroduction: Bool
    let isExistingInstallation: Bool
    var applicationIssue: String?
    struct ReaderRequest: Identifiable {
        let id = UUID()
        let articleID: String
        let recommendation: Bool
    }
    var readerRequest: ReaderRequest?
    var collectionRequest: SmartSource?
    @ObservationIgnored var routeTask: Task<Void, Never>?
    @ObservationIgnored weak var readerWindow: NSWindow?
    @ObservationIgnored var prepareToLeave: (() -> Bool)?
    @ObservationIgnored var pendingURLs: [URL] = []
    @ObservationIgnored var visibleReaderID: Article.ID?
    @ObservationIgnored private var appearanceReaderTransfer: Article.ID?

    init(defaults: UserDefaults = .standard) {
        preference = MacLayoutPreference(defaults: defaults)
        appearance = MacAppearancePreference(defaults: defaults)
        appearanceTour = MacAppearanceTour(automaticIntroduction: preference.needsIntroduction, defaults: defaults)
        showsIntroduction = preference.needsIntroduction
        isExistingInstallation = preference.isExistingInstallation
        if showsIntroduction {
            appearance.begin()
            showsAppearancePanel = true
        }
    }

    private func canChangeLayout() -> Bool {
        guard readerWindow?.attachedSheet == nil else {
            applicationIssue = String(localized: "Close the open dialog before changing layouts.")
            return false
        }
        guard prepareToLeave?() != false else {
            applicationIssue = String(localized: "Finish saving your writing before changing layouts.")
            return false
        }
        applicationIssue = nil
        return true
    }

    func beginAppearanceEditing() {
        appearance.begin()
        showsAppearancePanel = true
        applicationIssue = nil
    }

    func selectLayout(_ choice: MacLayoutMode) {
        guard choice != layout, canChangeLayout() else { return }
        transferReader()
        appearance.values.layout = choice
        appearanceTour.reconcile(layout: choice)
    }

    func startAppearanceTour() {
        beginAppearanceEditing()
        appearanceTour.start()
    }

    private func transferReader() {
        appearanceReaderTransfer = visibleReaderID
    }

    func restoreReaderAfterLayoutChange() {
        // A layout switch continues the current reading visit. In particular,
        // do not let the disappearing surface consume the new reader request.
        guard let articleID = appearanceReaderTransfer else { return }
        appearanceReaderTransfer = nil
        readerRequest = .init(articleID: articleID, recommendation: false)
    }

    func closeAppearancePanel(finishTour: Bool = false) {
        if finishTour { appearanceTour.finish() }
        appearance.end()
        showsAppearancePanel = false
        applicationIssue = nil
        if showsIntroduction { later() }
    }

    func restoreAppearance() {
        guard appearance.canRestore else { return }
        if appearance.originalLayout != layout {
            guard canChangeLayout() else { return }
            transferReader()
        }
        appearance.restore()
        appearanceTour.reconcile(layout: layout)
        applicationIssue = nil
    }

    func later() {
        preference.deferIntroduction()
        showsIntroduction = false
        deliverPendingURLs()
    }

    func canClose() -> Bool {
        guard prepareToLeave?() != false else { return false }
        closeAppearancePanel(finishTour: true)
        return true
    }

    private func deliverPendingURLs() {
        let urls = pendingURLs
        pendingURLs.removeAll()
        Task { @MainActor in
            await ReaderStore.shared.bootstrap()
            for url in urls { handleLayoutURL(url) }
        }
    }
}

@MainActor
func handleLayoutURL(_ url: URL) {
    if PlusInviteInbox.shared.accept(url) { return }
    let reader = NookReaderLink.destination(from: url)
    let source = WidgetShared.smartSourceRaw(from: url).flatMap(SmartSource.init(rawValue:))
    guard reader != nil || source != nil else { return }
    let coordinator = LayoutSelectionCoordinator.shared
    coordinator.routeTask?.cancel()
    coordinator.routeTask = Task { @MainActor in
        let store = ReaderStore.shared
        await store.bootstrap()
        guard !Task.isCancelled else { return }
        guard coordinator.prepareToLeave?() != false else {
            store.errorMessage = String(localized: "Finish saving your writing before opening another story.")
            return
        }
        if let source {
            store.isBrowserPresented = false
            store.selectedArticleID = nil
            store.selectSmartSource(source)
            if coordinator.layout == .magazine { coordinator.collectionRequest = source }
        }
        if let reader {
            guard let scope = store.syncFolderURL?.standardizedFileURL.path,
                  NookReaderLink.token(scope) == reader.libraryID else {
                store.errorMessage = String(localized: "This story belongs to another library. Open its sync folder in Settings.")
                return
            }
            let ids = store.libraryArticles.map(\.id)
            let articleID = await Task.detached(priority: .userInitiated) {
                ids.first { NookReaderLink.token($0) == reader.articleToken }
            }.value
            guard !Task.isCancelled, store.syncFolderURL?.standardizedFileURL.path == scope else { return }
            guard let articleID, store.article(withID: articleID) != nil else {
                store.errorMessage = String(localized: "This story is no longer in your library. The widget will update shortly.")
                return
            }
            coordinator.readerRequest = .init(articleID: articleID, recommendation: reader.recommendation)
        }
    }
}

struct LayoutRootView: View {
    @State private var selection = LayoutSelectionCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var windowBackground: Color {
        // The window host caches dynamic colors. Resolve a concrete color on
        // scheme/layout changes, including when leaving Magazine for Classic.
        var environment = EnvironmentValues()
        environment.colorScheme = colorScheme
        let color = selection.layout == .magazine ? NookTheme.canvas : Color(nsColor: .windowBackgroundColor)
        return Color(color.resolve(in: environment))
    }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if selection.layout == .classic {
                ContentView()
                } else {
                MagazineView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if selection.showsAppearancePanel {
                LiveAppearancePanel()
                    .frame(width: 300)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .frame(minWidth: selection.showsAppearancePanel ? 1220 : 920, minHeight: 640)
        .containerBackground(windowBackground, for: .window)
        .toolbarBackground(windowBackground, for: .windowToolbar)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: selection.showsAppearancePanel)
        .overlayPreferenceValue(AppearanceTourTargets.self) { targets in
            AppearanceTourOverlay(targets: targets)
        }
        .task(id: selection.layout) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            selection.restoreReaderAfterLayoutChange()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Customize appearance", systemImage: "slider.horizontal.3") {
                    if selection.showsAppearancePanel { selection.closeAppearancePanel() }
                    else { selection.beginAppearanceEditing() }
                }
                .help("Customize appearance")
                .pointerStyle(.link)
                .accessibilityIdentifier("live-appearance-toggle")
            }
        }
    }
}

/// Controls the window beside it; there is no second library or preview scene.
private struct LiveAppearancePanel: View {
    @State private var coordinator = LayoutSelectionCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var appearance: MacAppearancePreference { coordinator.appearance }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Appearance", systemImage: "slider.horizontal.3")
                    .font(.headline)
                Spacer()
                Button("Show appearance tour", systemImage: "questionmark.circle") {
                    coordinator.startAppearanceTour()
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).pointerStyle(.link)
                .help("Show appearance tour")
                .accessibilityIdentifier("appearance-tour-replay")
                Button("Close appearance controls", systemImage: "sidebar.right") {
                    coordinator.closeAppearancePanel()
                }
                .labelStyle(.iconOnly).buttonStyle(.plain).pointerStyle(.link)
                .help("Close appearance controls")
            }.padding(20)
            Divider().opacity(0.5)
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Make Nook yours.")
                            .font(.system(size: 25, weight: .semibold, design: .serif))
                        Text("Make yourself at home. Every choice is saved automatically.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("Layout")
                        HStack(spacing: 10) {
                            layoutChoice(.classic)
                            layoutChoice(.magazine)
                        }
                    }
                    .appearanceTourTarget(.layout)
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("Appearance")
                        HStack(spacing: 8) {
                            appearanceChoice(.system, "Auto", "circle.lefthalf.filled")
                            appearanceChoice(.light, "Light", "sun.max")
                            appearanceChoice(.dark, "Dark", "moon")
                        }
                    }
                    .appearanceTourTarget(.appearance)
                    VStack(alignment: .leading, spacing: 24) {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("Navigation position")
                        LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 8) {
                            navigationChoice(.top, "Above", "rectangle.topthird.inset.filled")
                            navigationChoice(.left, "Left", "sidebar.left")
                            navigationChoice(.right, "Right", "sidebar.right")
                            navigationChoice(.bottom, "Below", "rectangle.bottomthird.inset.filled")
                        }
                        if coordinator.layout == .classic {
                            Text("Magazine navigation options are kept for your next switch.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(coordinator.layout == .classic)
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("Magazine spacing")
                        HStack(spacing: 8) {
                            densityChoice(.comfortable, "Roomy", "rectangle.grid.1x2")
                            densityChoice(.compact, "Compact", "rectangle.grid.2x2")
                        }
                    }
                    .disabled(coordinator.layout == .classic)
                    }
                    .appearanceTourTarget(.arrangement)
                    if let issue = coordinator.applicationIssue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.red)
                    }
                }.padding(20)
            }
            .task(id: coordinator.appearanceTour.step) {
                guard let step = coordinator.appearanceTour.step, step != .finish else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                    proxy.scrollTo(step, anchor: .center)
                }
            }
            }
            Divider().opacity(0.5)
            VStack(spacing: 12) {
                Label("Changes saved automatically", systemImage: "checkmark.circle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button("Restore previous") { coordinator.restoreAppearance() }
                        .buttonStyle(.glass)
                        .disabled(!appearance.canRestore)
                        .help("Restore previous appearance")
                    Spacer()
                    Button("Done") { coordinator.closeAppearancePanel(finishTour: true) }
                        .buttonStyle(.glassProminent)
                }.controlSize(.large)
                Text("Your choices stay when you close this panel or reopen Nook.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(20)
                .appearanceTourTarget(.finish)
        }
        .background(.regularMaterial)
        .overlay(alignment: .leading) { Divider().opacity(0.5) }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: appearance.values)
        .accessibilityIdentifier("live-appearance-panel")
    }

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func layoutChoice(_ mode: MacLayoutMode) -> some View {
        Button {
            coordinator.selectLayout(mode)
        } label: {
            VStack(spacing: 9) {
                LayoutSkeleton(layout: mode, replay: 0)
                    .frame(width: 260, height: 170)
                    .scaleEffect(0.43)
                    .frame(width: 112, height: 74)
                    .clipped().allowsHitTesting(false).accessibilityHidden(true)
                HStack(spacing: 4) {
                    Text(mode == .classic ? "Classic" : "Magazine")
                    if coordinator.layout == mode { Image(systemName: "checkmark") }
                }.font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(coordinator.layout == mode ? NookTheme.accent.opacity(0.10) : .primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(coordinator.layout == mode ? NookTheme.accent.opacity(0.65) : .clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .accessibilityLabel(mode == .classic ? "Classic layout" : "Magazine Beta layout")
        .accessibilityAddTraits(coordinator.layout == mode ? .isSelected : [])
    }

    private func appearanceChoice(_ value: MacWindowAppearance, _ title: LocalizedStringKey, _ icon: String) -> some View {
        choice(title, icon: icon, selected: appearance.values.window == value) {
            appearance.values.window = value
        }
    }

    private func navigationChoice(_ value: MagazineNavigationPosition, _ title: LocalizedStringKey, _ icon: String) -> some View {
        choice(title, icon: icon, selected: appearance.values.navigation == value) {
            appearance.values.navigation = value
        }
    }

    private func densityChoice(_ value: MagazineDensity, _ title: LocalizedStringKey, _ icon: String) -> some View {
        choice(title, icon: icon, selected: appearance.values.density == value) {
            appearance.values.density = value
        }
    }

    private func choice(_ title: LocalizedStringKey, icon: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 20, weight: .light)).frame(height: 24)
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(selected ? NookTheme.accent.opacity(0.10) : .primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? NookTheme.accent.opacity(0.65) : .clear)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A finite demonstration, not a loading shimmer. It owns no real library data.
struct LayoutSkeleton: View {
    let layout: MacLayoutMode
    let replay: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var stage = 0
    @State private var isActive = true
    @Namespace private var hero

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                ForEach(0..<3) { _ in Circle().fill(.tertiary).frame(width: 5, height: 5) }
                Spacer()
                Capsule().fill(.quaternary).frame(width: 65, height: 9)
            }
            ZStack {
                if layout == .classic { classic }
                else { magazine }
                if stage == 3 {
                    writing
                        .padding(layout == .classic ? 20 : 0)
                        .transition(.opacity)
                }
            }
            HStack(spacing: 8) {
                ForEach(0..<3) { step in
                    Capsule().fill(step == min(2, max(0, stage - 1)) ? Color.primary.opacity(0.45) : Color.primary.opacity(0.1))
                        .frame(width: 16, height: 3)
                }
                Text(stage == 3 ? "Write" : (stage == 2 ? "Read" : "Explore"))
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            }.frame(height: 15)
        }
        .padding(12)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(layout == .classic
            ? "Preview: choose a list row, read in the adjacent pane, write in a sheet."
            : "Preview: explore a magazine, expand a story, write in Studio.")
        .task(id: "\(replay)-\(reduceMotion)-\(isActive)-\(scenePhase)") {
            guard !reduceMotion, isActive, scenePhase != .background else { stage = 0; return }
            stage = 0
            for next in 1...3 {
                do { try await Task.sleep(for: .milliseconds(next == 1 ? 900 : 1600)) }
                catch { return }
                withAnimation(.spring(duration: 0.35, bounce: 0.08)) { stage = next }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { notification in
            guard let window = notification.object as? NSWindow, window.isKeyWindow else { return }
            isActive = window.occlusionState.contains(.visible)
        }
    }

    private var classic: some View {
        HStack(spacing: 8) {
            lines(6).frame(width: 44)
            Divider()
            VStack(spacing: 9) {
                ForEach(0..<4) { index in
                    lines(2).padding(6)
                        .background(index == 1 && stage > 0 ? NookTheme.accent.opacity(0.2) : .clear,
                                    in: RoundedRectangle(cornerRadius: 4))
                }
            }.frame(maxWidth: .infinity)
            Divider()
            lines(stage >= 2 ? 9 : 3).frame(maxWidth: .infinity)
        }
    }

    private var magazine: some View {
        ZStack(alignment: .topLeading) {
            if stage < 2 {
                VStack(spacing: 9) {
                    story.matchedGeometryEffect(id: "story", in: hero)
                    HStack(spacing: 8) { lines(3); lines(3) }
                }
            } else {
                VStack(spacing: 14) {
                    story.matchedGeometryEffect(id: "story", in: hero)
                    lines(6)
                }
            }
        }
    }

    private var story: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 6).fill(NookTheme.accent.opacity(stage == 1 ? 0.22 : 0.09))
                .frame(height: stage < 2 ? 55 : 35)
            lines(2)
        }
    }

    private var writing: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { lines(1); Spacer(); Image(systemName: "checkmark.circle").foregroundStyle(.secondary) }
            lines(5)
            HStack { Image(systemName: "bold"); Image(systemName: "italic"); Image(systemName: "link") }
                .font(.caption).padding(8).background(.regularMaterial, in: Capsule())
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(NookTheme.card, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.08), radius: 6)
    }

    private func lines(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<count, id: \.self) { index in
                RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(index == 0 ? 0.18 : 0.08))
                    .frame(height: index == 0 ? 7 : 4)
                    .padding(.trailing, index % 3 == 2 ? 18 : 0)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Preserve SwiftUI's existing delegate, forwarding every method except the
/// close gate. The delegate is retained by the window probe, not a global window.
@MainActor
final class LayoutWindowCloseGate: NSObject, NSWindowDelegate {
    // NSObject's forwarding hooks are nonisolated. AppKit installs and queries
    // this window delegate on the main thread, including these hooks.
    nonisolated(unsafe) weak var original: (any NSWindowDelegate)?
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard LayoutSelectionCoordinator.shared.canClose() else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (original?.responds(to: selector) ?? false)
    }
    override func forwardingTarget(for selector: Selector!) -> Any? {
        original
    }
}

struct LayoutSelectionMenu: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Customize appearance") {
            LayoutSelectionCoordinator.shared.beginAppearanceEditing()
            openWindow(id: "main")
        }
    }
}

/// Observe Classic's selection at a leaf, not at the expensive split-view root.
struct ClassicAppearanceReaderObserver: View {
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onChange(of: ReaderStore.shared.selectedArticleID, initial: true) { _, id in
                LayoutSelectionCoordinator.shared.visibleReaderID = id
            }
    }
}
