import Foundation
import Observation

/// Guidance is independent of the appearance transaction: finishing or skipping
/// the tour never applies, cancels, or changes the user's appearance choices.
@MainActor @Observable
public final class MacAppearanceTour {
    public enum Step: String, Hashable, Sendable {
        case layout, appearance, arrangement, finish
    }

    public static let handledKey = "macAppearanceTourHandled"
    public private(set) var step: Step?
    @ObservationIgnored private let defaults: UserDefaults

    public init(automaticIntroduction: Bool, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if automaticIntroduction && !defaults.bool(forKey: Self.handledKey) {
            step = .layout
        }
    }

    public func steps(for layout: MacLayoutMode) -> [Step] {
        layout == .magazine
            ? [.layout, .appearance, .arrangement, .finish]
            : [.layout, .appearance, .finish]
    }

    public func start() { step = .layout }

    public func advance(layout: MacLayoutMode) {
        guard let step, let index = steps(for: layout).firstIndex(of: step) else { return }
        let steps = steps(for: layout)
        if index + 1 < steps.count { self.step = steps[index + 1] }
        else { finish() }
    }

    public func back(layout: MacLayoutMode) {
        guard let step, let index = steps(for: layout).firstIndex(of: step), index > 0 else { return }
        self.step = steps(for: layout)[index - 1]
    }

    public func reconcile(layout: MacLayoutMode) {
        if step == .arrangement && layout == .classic { step = .appearance }
    }

    public func finish() {
        guard step != nil else { return }
        step = nil
        defaults.set(true, forKey: Self.handledKey)
    }
}
