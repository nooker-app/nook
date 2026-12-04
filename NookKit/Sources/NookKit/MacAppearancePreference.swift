import Foundation
import Observation

public enum MacLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case classic, magazine
    public var id: Self { self }
}

public enum MacWindowAppearance: String, CaseIterable, Sendable {
    case system, light, dark
}

public enum MagazineNavigationPosition: String, CaseIterable, Sendable {
    case top, left, right, bottom
}

public enum MagazineDensity: String, CaseIterable, Sendable {
    case comfortable, compact
}

public struct MacAppearanceValues: Equatable, Sendable {
    public var layout: MacLayoutMode
    public var window: MacWindowAppearance
    public var navigation: MagazineNavigationPosition
    public var density: MagazineDensity
}

/// Every appearance choice is saved when it changes, independently of panel
/// visibility or app lifetime. There is no separate editing or confirmation state.
@MainActor @Observable
public final class MacAppearancePreference {
    public static let layoutKey = "macLayoutMode"
    public static let windowKey = "macWindowAppearance"
    public static let navigationKey = "magazineNavigationPosition"
    public static let densityKey = "magazineDensity"

    public var values: MacAppearanceValues {
        didSet {
            guard values != oldValue else { return }
            persist()
        }
    }
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = MacAppearanceValues(
            layout: MacLayoutMode(rawValue: defaults.string(forKey: Self.layoutKey) ?? "") ?? .classic,
            window: MacWindowAppearance(rawValue: defaults.string(forKey: Self.windowKey) ?? "") ?? .system,
            navigation: MagazineNavigationPosition(rawValue: defaults.string(forKey: Self.navigationKey) ?? "") ?? .top,
            density: MagazineDensity(rawValue: defaults.string(forKey: Self.densityKey) ?? "") ?? .comfortable)
    }

    private func persist() {
        defaults.set(values.layout.rawValue, forKey: Self.layoutKey)
        defaults.set(values.window.rawValue, forKey: Self.windowKey)
        defaults.set(values.navigation.rawValue, forKey: Self.navigationKey)
        defaults.set(values.density.rawValue, forKey: Self.densityKey)
    }

}
