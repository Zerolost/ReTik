
import SwiftUI

struct DDColor {
    let light: Color
    let dark: Color
    init(_ c: Color) { light = c; dark = c }
    init(light: Color, dark: Color) { self.light = light; self.dark = dark }
    func color(for scheme: ColorScheme) -> Color { scheme == .dark ? dark : light }
}

enum DDFontSize { case caption, body, headline, title, displayLarge, splash }

struct DDTheme {
    static let sheetCornerRadius: CGFloat = 32
    static let shareSheetHeight: CGFloat = 300

    struct Media {
        let scrim = DDColor(.black.opacity(0.35))
        let strongScrim = DDColor(.ddBackground)
        let onMedia = DDColor(.white)
        let onMediaSecondary = DDColor(.white.opacity(0.72))
        let chromeFill = DDColor(.black.opacity(0.35))



        let expandedRailOpticalInset: CGFloat = 6

        let actionGlyphStroke: CGFloat = 1.8
        let actionGlyphSize: CGFloat = 27
        let moduleGlyphSize: CGFloat = 20
        let moreGlyphSize: CGFloat = 23
        let inputInactiveRailOpacity: Double = 0.25
        let progressRingWidth: CGFloat = 3.2
        let progressRingTrackOpacity: Double = 0.22
        let actionItemSpacing: CGFloat = 9
        let actionGroupSpacing: CGFloat = 12
    }
    struct Status {
        let danger = DDColor(Color(red: 1.0, green: 0.17, blue: 0.33))
        let warning = DDColor(.orange)
        let success = DDColor(.green)
    }
    struct Typography {
        func pointSize(_ s: DDFontSize) -> CGFloat {
            switch s {
            case .caption: 12
            case .body: 15
            case .headline: 17
            case .title: 22
            case .displayLarge: 29
            case .splash: 52
            }
        }
    }
    let media = Media()
    let status = Status()
    let typography = Typography()

    struct Messages {
        let sidebarTint = Color.ddMessageListBackground
        let pinnedRow = Color.ddMessagePinnedRow
        let selectedRow = Color.ddMessagePinnedRow
        let splitDivider = Color.ddMessageSplitDivider
        let splitDividerWidth: CGFloat = 1
        let headerHeight: CGFloat = 60
    }
    let messages = Messages()
    let accent = DDColor(Color(red: 1.0, green: 0.17, blue: 0.33))
}

extension EnvironmentValues {
    @Entry var appTheme = DDTheme()

    @Entry var ddScale: CGFloat = 1
}

enum DDElevation { case mediaLabel, floatingPanel }

extension View {
    func themeShadow(_ e: DDElevation) -> some View {
        switch e {
        case .mediaLabel: shadow(color: .black.opacity(0.45), radius: 3, y: 1)
        case .floatingPanel: shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        }
    }
}

extension ShapeStyle where Self == Color {
    static var themeTextPrimary: Color { .primary }
    static var themeTextSecondary: Color { .secondary }
}



extension View {



    @ViewBuilder
    func ddGlassCircle(_ tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if let tint {
                self.foregroundStyle(.primary).glassEffect(.regular.tint(tint.opacity(0.22)).interactive(), in: .circle)
            } else {
                self.foregroundStyle(.primary).glassEffect(.regular.interactive(), in: .circle)
            }
        } else {
            self
                .foregroundStyle(.primary)
                .background(tint.map { $0.opacity(0.22) } ?? .clear, in: Circle())
                .background(.ultraThinMaterial, in: Circle())
        }
    }
}

extension View {

    @ViewBuilder
    func ddGlassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            self.foregroundStyle(.primary).glassEffect(.regular.interactive(), in: .capsule)
        } else {
            self.foregroundStyle(.primary).background(.ultraThinMaterial, in: Capsule())
        }
    }
}



extension View {
    func ddMediaGlassCircle(_ tint: Color? = nil) -> some View {
        ddGlassCircle(tint).environment(\.colorScheme, .dark)
    }

    func ddMediaGlassCapsule() -> some View {
        ddGlassCapsule().environment(\.colorScheme, .dark)
    }
}

struct GlassBackground: View {
    var body: some View { Rectangle().fill(.regularMaterial).ignoresSafeArea() }
}

enum WuWeiDesign {
    enum Spacing {
        static let xs: CGFloat = 6
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
    }
}


extension EnvironmentValues {
    @Entry var dyRootRailTab: DYTab? = nil

    @Entry var dyCommentTrailingCleared: Bool = false

    @Entry var dyHingeClosed: Bool = false
}
