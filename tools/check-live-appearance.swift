// Compile with the shipping MacAppearancePreference.swift, without app services.
// xcrun swiftc -parse-as-library -swift-version 6 \
//   NookKit/Sources/NookKit/MacAppearancePreference.swift \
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
        print("PASS: live edits, rollback, reentry, persistence, unrelated state, and defaults")
    }
}
