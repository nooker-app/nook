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

        appearance.begin()
        appearance.values.layout = .magazine
        appearance.values.window = .dark
        appearance.values.navigation = .right
        appearance.values.density = .compact
        precondition(defaults.object(forKey: "macLayoutMode") == nil, "Live edits must not persist")
        appearance.begin() // Hiding/reopening controls must not replace the original.
        defaults.set("a newly written draft", forKey: "unrelatedState")
        appearance.cancel()
        precondition(appearance.values.layout == .classic)
        precondition(appearance.values.navigation == .top)
        precondition(appearance.values.window == .system)
        precondition(appearance.values.density == .comfortable)
        precondition(defaults.string(forKey: "unrelatedState") == "a newly written draft")
        precondition(!appearance.isEditing)

        appearance.begin()
        appearance.values.layout = .magazine
        appearance.values.window = .light
        appearance.values.navigation = .bottom
        appearance.values.density = .compact
        appearance.commit()
        let reopened = MacAppearancePreference(defaults: defaults)
        precondition(reopened.values == appearance.values, "Apply must survive a relaunch")
        precondition(!appearance.isEditing)
        appearance.cancel()
        precondition(appearance.values == reopened.values, "Cancel after Apply must be inert")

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

        appearance.begin()
        appearance.values.window = .dark
        firstVisit.finish() // Skip; the live appearance edit remains pending.
        precondition(appearance.isEditing && appearance.values.window == .dark)
        precondition(defaults.string(forKey: MacAppearancePreference.windowKey) == "unknown")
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
        precondition(appearance.isEditing, "Finishing guidance never applies appearance")
        appearance.cancel()
        print("PASS: appearance transactions; first-visit, replay, adaptive steps, and independent tour dismissal")
    }
}
