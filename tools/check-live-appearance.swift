// Compile with the shipping MacAppearancePreference.swift, without app services.
// xcrun swiftc -parse-as-library -swift-version 6 \
//   NookKit/Sources/NookKit/MacAppearancePreference.swift \
//   NookKit/Sources/NookKit/MacAppearanceTour.swift \
//   tools/check-live-appearance.swift -o /tmp/check-live-appearance
// /tmp/check-live-appearance
import Foundation

@main
struct CheckLiveAppearance {
    @MainActor static func main() {
        let suite = "nook.live-appearance-check.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let appearance = MacAppearancePreference(defaults: defaults)
        precondition(appearance.values.layout == .classic)
        precondition(appearance.values.window == .system)
        precondition(appearance.values.navigation == .top)
        precondition(appearance.values.density == .comfortable)
        precondition(defaults.object(forKey: MacAppearancePreference.layoutKey) == nil,
                     "Reading defaults must not write settings")

        func expectSaved() {
            precondition(MacAppearancePreference(defaults: defaults).values == appearance.values,
                         "Each choice must persist without Done or a close event")
        }

        appearance.begin()
        precondition(!appearance.canRestore)
        appearance.values.layout = .magazine
        expectSaved()
        appearance.values.window = .dark
        expectSaved()
        appearance.values.navigation = .right
        expectSaved()
        appearance.values.density = .compact
        expectSaved()
        precondition(appearance.canRestore)
        appearance.begin() // Replaying guidance must not replace the restore point.
        defaults.set("a newly written draft", forKey: "unrelatedState")
        appearance.restore()
        precondition(appearance.values.layout == .classic)
        precondition(appearance.values.navigation == .top)
        precondition(appearance.values.window == .system)
        precondition(appearance.values.density == .comfortable)
        precondition(defaults.string(forKey: "unrelatedState") == "a newly written draft")
        precondition(!appearance.canRestore)
        expectSaved()

        appearance.values.layout = .magazine
        appearance.values.window = .light
        appearance.values.navigation = .bottom
        appearance.values.density = .compact
        expectSaved()
        appearance.end() // Closing the panel must never roll back saved choices.
        let reopened = MacAppearancePreference(defaults: defaults)
        precondition(reopened.values == appearance.values)
        precondition(!appearance.canRestore)
        appearance.restore()
        precondition(appearance.values == reopened.values, "A closed editor has no restore point")
        appearance.begin()
        appearance.values.window = .dark
        expectSaved()
        appearance.restore()
        precondition(appearance.values == reopened.values, "Reopening captures the latest saved look")
        expectSaved()
        appearance.end()

        defaults.set("unknown", forKey: MacAppearancePreference.navigationKey)
        defaults.set("unknown", forKey: MacAppearancePreference.windowKey)
        defaults.set("unknown", forKey: MacAppearancePreference.densityKey)
        let fallback = MacAppearancePreference(defaults: defaults)
        precondition(fallback.values.navigation == .top)
        precondition(fallback.values.window == .system)
        precondition(fallback.values.density == .comfortable)
        precondition(fallback.values.layout == .magazine)
        let existing = MacAppearanceTour(automaticIntroduction: false, defaults: defaults)
        precondition(existing.step == nil, "Updates must not force existing users into a tour")
        let firstVisit = MacAppearanceTour(automaticIntroduction: true, defaults: defaults)
        precondition(firstVisit.step == .layout)
        firstVisit.back(layout: .classic)
        precondition(firstVisit.step == .layout)
        firstVisit.advance(layout: .classic)
        precondition(firstVisit.step == .appearance)
        firstVisit.advance(layout: .classic)
        precondition(firstVisit.step == .finish, "Skip unavailable Magazine controls")
        firstVisit.back(layout: .magazine)
        precondition(firstVisit.step == .arrangement)
        firstVisit.reconcile(layout: .classic)
        precondition(firstVisit.step == .appearance, "Changing layout must not strand the guide")

        appearance.values.window = .dark
        firstVisit.finish() // Skipping guidance leaves the automatically saved look intact.
        precondition(appearance.values.window == .dark)
        expectSaved()
        precondition(firstVisit.step == nil && defaults.bool(forKey: MacAppearanceTour.handledKey))
        let nextVisit = MacAppearanceTour(automaticIntroduction: true, defaults: defaults)
        precondition(nextVisit.step == nil, "Skipped/completed tours must not return on launch")
        nextVisit.start()
        precondition(nextVisit.step == .layout, "The guide can always be replayed")
        for expected: MacAppearanceTour.Step in [.appearance, .arrangement, .finish] {
            nextVisit.advance(layout: .magazine)
            precondition(nextVisit.step == expected)
        }
        nextVisit.advance(layout: .magazine)
        precondition(nextVisit.step == nil)
        precondition(appearance.values.window == .dark)
        expectSaved()
        print("PASS: immediate persistence, close/reopen, explicit saved restoration, unrelated state, and tour independence")
    }
}
