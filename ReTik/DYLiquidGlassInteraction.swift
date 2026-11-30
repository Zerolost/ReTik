import SwiftUI

enum DYLiquidGlassInteractionDensity {
    case regular
    case dense

    var pressedScale: CGFloat {
        switch self {
        case .regular: 0.965
        case .dense: 0.978
        }
    }

    var pressedOpacity: Double {
        switch self {
        case .regular: 0.86
        case .dense: 0.9
        }
    }

    var selectedScale: CGFloat {
        switch self {
        case .regular: 1
        case .dense: 1
        }
    }
}

enum DYLiquidGlassInteraction {
    static let stateSpring = Animation.spring(response: 0.28, dampingFraction: 0.82, blendDuration: 0.08)
    static let pressSpring = Animation.spring(response: 0.2, dampingFraction: 0.86, blendDuration: 0.05)
    static let reduceMotionAnimation = Animation.easeOut(duration: 0.12)

    static func animation(reduceMotion: Bool, preferred: Animation? = nil) -> Animation? {
        reduceMotion ? reduceMotionAnimation : (preferred ?? stateSpring)
    }

    static func stateTransaction(reduceMotion: Bool, preferred: Animation? = nil) -> Transaction {
        var transaction = Transaction(animation: animation(reduceMotion: reduceMotion, preferred: preferred))
        transaction.disablesAnimations = reduceMotion
        return transaction
    }

    static func transition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.82))
    }
}

struct LiquidGlassInteractiveButtonStyle: ButtonStyle {
    var isSelected = false
    var density: DYLiquidGlassInteractionDensity = .regular
    var pressedOffset: CGSize = .zero
    var preferredAnimation: Animation?

    init(
        isSelected: Bool = false,
        density: DYLiquidGlassInteractionDensity = .regular,
        pressedOffset: CGSize = .zero,
        animation: Animation? = nil
    ) {
        self.isSelected = isSelected
        self.density = density
        self.pressedOffset = pressedOffset
        self.preferredAnimation = animation
    }

    func makeBody(configuration: Configuration) -> some View {
        DYLiquidGlassInteractiveButtonBody(
            configuration: configuration,
            isSelected: isSelected,
            density: density,
            pressedOffset: pressedOffset,
            preferredAnimation: preferredAnimation
        )
    }
}

private struct DYLiquidGlassInteractiveButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isSelected: Bool
    let density: DYLiquidGlassInteractionDensity
    let pressedOffset: CGSize
    let preferredAnimation: Animation?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var state: DYLiquidGlassButtonState {
        DYLiquidGlassButtonState(isPressed: configuration.isPressed, isSelected: isSelected)
    }

    private var scale: CGFloat {
        guard !reduceMotion else { return 1 }
        let pressScale = configuration.isPressed ? density.pressedScale : 1
        let selectionScale = isSelected ? density.selectedScale : 1
        return pressScale * selectionScale
    }

    private var opacity: Double {
        configuration.isPressed ? density.pressedOpacity : 1
    }

    private var offset: CGSize {
        reduceMotion || !configuration.isPressed ? .zero : pressedOffset
    }

    var body: some View {
        configuration.label
            .scaleEffect(scale)
            .opacity(opacity)
            .offset(offset)
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(
                DYLiquidGlassInteraction.animation(reduceMotion: reduceMotion, preferred: preferredAnimation),
                value: state
            )
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }
}

private struct DYLiquidGlassButtonState: Equatable {
    let isPressed: Bool
    let isSelected: Bool
}

struct DYLiquidGlassInteractiveModifier: ViewModifier {
    let isActive: Bool
    let density: DYLiquidGlassInteractionDensity
    let activeScale: CGFloat?
    let activeOffset: CGSize
    let cornerRadius: CGFloat?
    let activeCornerRadius: CGFloat?
    let preferredAnimation: Animation?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var scale: CGFloat {
        guard !reduceMotion else { return 1 }
        return isActive ? (activeScale ?? density.pressedScale) : 1
    }

    private var offset: CGSize {
        reduceMotion || !isActive ? .zero : activeOffset
    }

    private var resolvedCornerRadius: CGFloat? {
        guard let cornerRadius else { return nil }
        guard isActive, !reduceMotion else { return cornerRadius }
        return activeCornerRadius ?? cornerRadius
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let transformed = content
            .scaleEffect(scale)
            .offset(offset)
            .animation(
                DYLiquidGlassInteraction.animation(reduceMotion: reduceMotion, preferred: preferredAnimation),
                value: isActive
            )
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        if let resolvedCornerRadius {
            transformed.clipShape(RoundedRectangle(cornerRadius: resolvedCornerRadius, style: .continuous))
        } else {
            transformed
        }
    }
}

struct DYLiquidGlassStateAnimation<Value: Equatable>: ViewModifier {
    let value: Value
    let preferredAnimation: Animation?
    let contentTransition: ContentTransition?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        let animated = content
            .animation(
                DYLiquidGlassInteraction.animation(reduceMotion: reduceMotion, preferred: preferredAnimation),
                value: value
            )
            .transaction { transaction in
                if reduceMotion {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        if let contentTransition {
            animated.contentTransition(reduceMotion ? .identity : contentTransition)
        } else {
            animated
        }
    }
}

extension View {
    func dyLiquidGlassInteractive(
        isActive: Bool,
        density: DYLiquidGlassInteractionDensity = .regular,
        activeScale: CGFloat? = nil,
        activeOffset: CGSize = .zero,
        cornerRadius: CGFloat? = nil,
        activeCornerRadius: CGFloat? = nil,
        animation: Animation? = nil
    ) -> some View {
        modifier(
            DYLiquidGlassInteractiveModifier(
                isActive: isActive,
                density: density,
                activeScale: activeScale,
                activeOffset: activeOffset,
                cornerRadius: cornerRadius,
                activeCornerRadius: activeCornerRadius,
                preferredAnimation: animation
            )
        )
    }

    func dyLiquidGlassStateAnimation<Value: Equatable>(
        _ value: Value,
        animation: Animation? = nil,
        contentTransition: ContentTransition? = nil
    ) -> some View {
        modifier(
            DYLiquidGlassStateAnimation(
                value: value,
                preferredAnimation: animation,
                contentTransition: contentTransition
            )
        )
    }
}
