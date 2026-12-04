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
                         "Each choice must persist without a confirmation or close event")
        }

        defaults.set("a newly written draft", forKey: "unrelatedState")
        appearance.values.layout = .magazine
        expectSaved()
        appearance.values.window = .dark
        expectSaved()
        appearance.values.navigation = .right
        expectSaved()
        appearance.values.density = .compact
        expectSaved()
        precondition(defaults.string(forKey: "unrelatedState") == "a newly written draft")

        appearance.values.layout = .classic
        expectSaved()
        appearance.values.layout = .magazine
        appearance.values.window = .light
        appearance.values.navigation = .bottom
        appearance.values.density = .compact
        expectSaved()
        let reopened = MacAppearancePreference(defaults: defaults)
        precondition(reopened.values == appearance.values)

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
        firstVisit.advance(layout: .magazine)
        precondition(firstVisit.step == .arrangement)
        firstVisit.back(layout: .magazine)
        precondition(firstVisit.step == .appearance)
        firstVisit.advance(layout: .magazine)
        precondition(firstVisit.step == .arrangement)
        firstVisit.reconcile(layout: .classic)
        precondition(firstVisit.step == .appearance, "Changing layout must not strand the guide")

        appearance.values.window = .dark
        firstVisit.advance(layout: .classic) // Classic ends after its appearance tip.
        precondition(appearance.values.window == .dark)
        expectSaved()
        precondition(firstVisit.step == nil && defaults.bool(forKey: MacAppearanceTour.handledKey))
        let nextVisit = MacAppearanceTour(automaticIntroduction: true, defaults: defaults)
        precondition(nextVisit.step == nil, "Skipped/completed tours must not return on launch")
        nextVisit.start()
        precondition(nextVisit.step == .layout, "The guide can always be replayed")
        for expected: MacAppearanceTour.Step in [.appearance, .arrangement] {
            nextVisit.advance(layout: .magazine)
            precondition(nextVisit.step == expected)
        }
        nextVisit.advance(layout: .magazine)
        precondition(nextVisit.step == nil)
        precondition(appearance.values.window == .dark)
        expectSaved()
        nextVisit.start()
        nextVisit.finish() // Skip leaves the saved look intact as well.
        precondition(nextVisit.step == nil)
        expectSaved()
        print("PASS: immediate persistence, reopening, unrelated state, and two/three-step tour independence")
    }
}
