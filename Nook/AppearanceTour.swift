import NookKit
import SwiftUI

struct AppearanceTourTargets: PreferenceKey {
    static var defaultValue: [MacAppearanceTour.Step: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [MacAppearanceTour.Step: Anchor<CGRect>],
                       nextValue: () -> [MacAppearanceTour.Step: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    func appearanceTourTarget(_ step: MacAppearanceTour.Step) -> some View {
        id(step).anchorPreference(key: AppearanceTourTargets.self, value: .bounds) { [step: $0] }
    }
}

/// Only the coach card receives input. Its line and target outline leave all
/// real controls and the reading surface interactive, including while scrolling.
struct AppearanceTourOverlay: View {
    let targets: [MacAppearanceTour.Step: Anchor<CGRect>]
    @State private var coordinator = LayoutSelectionCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cardHeight: CGFloat = 220
    private let cardWidth: CGFloat = 286

    var body: some View {
        GeometryReader { geometry in
            if coordinator.showsAppearancePanel,
               let step = coordinator.appearanceTour.step,
               let anchor = targets[step] {
                let rect = geometry[anchor]
                let visible = rect.intersection(CGRect(origin: .zero, size: geometry.size).insetBy(dx: 8, dy: 8))
                if !visible.isNull && visible.height > 24 {
                    let left = max(16, rect.minX - cardWidth - 28)
                    let top = max(16, min(visible.midY - cardHeight / 2, geometry.size.height - cardHeight - 16))
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(NookTheme.accent.opacity(0.75), lineWidth: 1.5)
                            .background(NookTheme.accent.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
                            .frame(width: visible.width + 12, height: visible.height + 12)
                            .offset(x: visible.minX - 6, y: visible.minY - 6)
                            .allowsHitTesting(false).accessibilityHidden(true)
                        Path { path in
                            let start = CGPoint(x: left + cardWidth, y: top + cardHeight / 2)
                            let end = CGPoint(x: visible.minX - 6, y: visible.midY)
                            path.move(to: start)
                            path.addCurve(to: end,
                                          control1: CGPoint(x: start.x + 12, y: start.y),
                                          control2: CGPoint(x: end.x - 12, y: end.y))
                        }
                        .stroke(NookTheme.accent.opacity(0.8), lineWidth: 1.5)
                        .allowsHitTesting(false).accessibilityHidden(true)
                        AppearanceCoachCard(step: step)
                            .frame(width: cardWidth)
                            .fixedSize(horizontal: false, vertical: true)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                            .offset(x: left, y: top)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: coordinator.appearanceTour.step)
    }
}

private struct AppearanceCoachCard: View {
    let step: MacAppearanceTour.Step
    @State private var coordinator = LayoutSelectionCoordinator.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AccessibilityFocusState private var isHeadingFocused: Bool
    private var tour: MacAppearanceTour { coordinator.appearanceTour }
    private var steps: [MacAppearanceTour.Step] { tour.steps(for: coordinator.layout) }
    private var index: Int { steps.firstIndex(of: step) ?? 0 }

    private var title: LocalizedStringKey {
        switch step {
        case .layout: "Find your reading space"
        case .appearance: "Try a different light"
        case .arrangement: "Put things within reach"
        case .finish: "Already saved, just for you"
        }
    }

    private var message: LocalizedStringKey {
        switch step {
        case .layout: "Choose Classic or Magazine here. The actual Nook window changes immediately, and you can keep using it during this tour."
        case .appearance: "Try Light or Dark and look at the window beside this panel. Auto follows your Mac's appearance."
        case .arrangement: "Move the navigation to any edge, then try closer card spacing. You can scroll and open a story to see how it feels."
        case .finish: "Every choice is saved automatically, even when you close this panel or restart Nook. Restore previous appearance brings back the look from when you opened this panel."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("A quick tour").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NookTheme.accent)
                Spacer()
                Text("\(index + 1) / \(steps.count)")
                    .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.secondary)
                Button("Skip tour", systemImage: "xmark") { tour.finish() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).pointerStyle(.link)
                    .help("Skip tour")
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.system(size: 19, weight: .semibold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($isHeadingFocused)
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.element) { position, _ in
                    Capsule().fill(position <= index ? NookTheme.accent.opacity(0.8) : .primary.opacity(0.12))
                        .frame(height: 3)
                }
            }.accessibilityHidden(true)
            HStack {
                Button("Previous tip", systemImage: "chevron.left") { tour.back(layout: coordinator.layout) }
                    .labelStyle(.iconOnly).buttonStyle(.glass).disabled(index == 0)
                    .help("Previous tip")
                Spacer()
                Button {
                    tour.advance(layout: coordinator.layout)
                } label: {
                    Text(step == .finish ? "Finish tour" : "Next tip")
                }
                .buttonStyle(.glassProminent)
                .accessibilityIdentifier("appearance-tour-next")
            }.controlSize(.regular).pointerStyle(.link)
        }
        .padding(20)
        .background {
            if reduceTransparency {
                RoundedRectangle(cornerRadius: 20).fill(.background)
            }
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("appearance-tour-card")
        .task(id: step) {
            // VoiceOver focus only; do not steal keyboard focus from app controls.
            isHeadingFocused = true
        }
    }
}
