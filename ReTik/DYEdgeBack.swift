import SwiftUI




struct DYEdgeBackStrip: ViewModifier {
    var enabled = true
    let action: () -> Void


    static let stripWidth: CGFloat = 22

    static func shouldGoBack(translation: CGSize, predicted: CGSize) -> Bool {
        let horizontal = abs(translation.width) > abs(translation.height) * 1.2
        return horizontal && (translation.width > 70 || predicted.width > 140)
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .leading) {
            if enabled {
                Color.clear
                    .frame(width: Self.stripWidth)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 8, coordinateSpace: .global)
                            .onEnded { v in
                                if Self.shouldGoBack(translation: v.translation, predicted: v.predictedEndTranslation) {
                                    action()
                                }
                            }
                    )
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("douyin.edge.back")
            }
        }
    }
}

extension View {

    func dyEdgeBack(enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        modifier(DYEdgeBackStrip(enabled: enabled, action: action))
    }
}
