import SwiftUI
import UIKit








@MainActor
final class DYTouchpadLink {
    static let shared = DYTouchpadLink()
    struct Player {
        let owner: UUID
        var seekBegan: () -> Void
        var seekChanged: (CGFloat, CGFloat) -> Void
        var seekEnded: () -> Void
        var boost: (Bool) -> Void
        var lockBoost: () -> Void
        var unlockBoost: () -> Void
    }
    private(set) var player: Player?
    func attach(_ p: Player) { player = p }
    func detach(_ owner: UUID) { if player?.owner == owner { player = nil } }
}


@MainActor
final class DYTouchpadDanmaku: ObservableObject {
    static let shared = DYTouchpadDanmaku()
    @Published private(set) var items: [DYDanmaku] = []
    @Published private(set) var clock = DYDanmakuClock()
    private var owner: UUID?
    func publish(owner o: UUID, items i: [DYDanmaku], clock c: DYDanmakuClock) {
        if owner != o || i.count != items.count || i.first?.id != items.first?.id || i.last?.id != items.last?.id { items = i }
        owner = o
        clock = c
    }
    func clear(_ o: UUID) {
        guard owner == o else { return }
        owner = nil; items = []
    }
}


@MainActor
final class DYTouchpadHold {
    static let shared = DYTouchpadHold()
    var composing = false
}


struct DYTouchpadActions { let id: String; let view: AnyView }
struct DYTouchpadActionsKey: PreferenceKey {
    static var defaultValue: DYTouchpadActions? { nil }
    static func reduce(value: inout DYTouchpadActions?, nextValue: () -> DYTouchpadActions?) {
        if value == nil { value = nextValue() }
    }
}

extension EnvironmentValues {

    @Entry var dyTouchpadEngaged = false
}

struct DYTouchpadPane: View {
    var onTap: () -> Void

    var onPage: ((Int) -> Void)?

    var hint: String? = nil
    @ObservedObject private var dm = DYTouchpadDanmaku.shared
    @GestureState private var holding = false
    @State private var boostOn = false
    @State private var lockDone = false
    @State private var lastBoostEnd = Date.distantPast
    @State private var axis: Axis?
    @State private var seeking = false

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color.black
                if !dm.items.isEmpty {
                    DYTouchpadDanmakuLayer(items: dm.items, clock: dm.clock)
                        .accessibilityElement()
                        .accessibilityIdentifier("douyin.touchpad.danmaku")
                        .accessibilityValue("\(dm.items.count)")
                }
                DYCornerBrackets()
                    .padding(.horizontal, 20).padding(.vertical, 18)
                    .allowsHitTesting(false)
                if let hint {
                    Text(hint).font(.footnote).foregroundStyle(Color.white.opacity(0.45))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 34)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("douyin.touchpad.hint")
                }
                pad(g.size)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.touchpad")
    }

    private var link: DYTouchpadLink { .shared }

    private func pad(_ size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 10)
                .onChanged { v in
                    guard !holding, !boostOn else { return }
                    if axis == nil {
                        axis = abs(v.translation.width) > abs(v.translation.height) ? .horizontal : .vertical
                    }
                    guard axis == .horizontal else { return }
                    if !seeking { seeking = true; link.player?.seekBegan(); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
                    link.player?.seekChanged(v.translation.width, max(size.width, 1))
                }
                .onEnded { v in
                    defer { axis = nil }

                    if boostOn || holding || Date().timeIntervalSince(lastBoostEnd) < 0.5 { return }
                    if axis == .vertical {

                        let dy = v.translation.height, p = v.predictedEndTranslation.height
                        if dy < -60 || p < -180 { page(1) } else if dy > 60 || p > 180 { page(-1) }
                        return
                    }
                    if seeking { seeking = false; link.player?.seekEnded() }
                })
            .simultaneousGesture(LongPressGesture(minimumDuration: DYBoostTiming.holdSeconds)
                .sequenced(before: DragGesture(minimumDistance: 0))
                .updating($holding) { value, state, _ in
                    if case .second(true, _) = value { state = true }
                }
                .onChanged { value in
                    guard case .second(true, let drag?) = value, boostOn, !lockDone else { return }
                    let dy = drag.translation.height
                    guard abs(dy) > 50 else { return }
                    lockDone = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if dy > 0 { link.player?.lockBoost() } else { link.player?.unlockBoost() }
                })
            .onChange(of: holding) { _, on in
                if on {
                    guard !seeking else { return }
                    boostOn = true; lockDone = false
                    link.player?.boost(true)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                } else if boostOn {
                    boostOn = false
                    lastBoostEnd = Date()
                    link.player?.boost(false)
                }
            }
            .simultaneousGesture(TapGesture().onEnded {

                if boostOn || Date().timeIntervalSince(lastBoostEnd) < 0.8 || seeking { return }
                onTap()
            })
            .accessibilityIdentifier("douyin.touchpad.pad")
    }

    private func page(_ step: Int) {
        guard let onPage else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onPage(step)
    }
}


private struct DYTouchpadDanmakuLayer: View {
    let items: [DYDanmaku]
    let clock: DYDanmakuClock
    private let deduplicate = DYDanmakuPolicy.deduplicate
    @AppStorage(DYDanmakuPolicy.densityKey) private var densityRaw = DYDanmakuPolicy.Density.standard.rawValue
    var body: some View {
        GeometryReader { g in
            let density = DYDanmakuPolicy.Density(rawValue: densityRaw) ?? .standard
            let top: CGFloat = 16
            let height = max(0, g.size.height - 40 - top)
            let cap = [3, 5, 8][min(max(density.rawValue, 0), 2)]
            let lanes = min(cap, Int(height / DYDanmakuStyle.laneHeight))
            DYDanmakuLiveSurface(items: items, clock: clock, regionTop: top, regionHeight: height,
                                 lanes: lanes, density: .dense, deduplicate: deduplicate)
                .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }
}


struct DYCornerBrackets: View {
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height, l: CGFloat = 26, r: CGFloat = 8
            Path { p in
                p.move(to: CGPoint(x: 0, y: l)); p.addLine(to: CGPoint(x: 0, y: r))
                p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero); p.addLine(to: CGPoint(x: l, y: 0))
                p.move(to: CGPoint(x: w - l, y: 0)); p.addLine(to: CGPoint(x: w - r, y: 0))
                p.addQuadCurve(to: CGPoint(x: w, y: r), control: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w, y: l))
                p.move(to: CGPoint(x: 0, y: h - l)); p.addLine(to: CGPoint(x: 0, y: h - r))
                p.addQuadCurve(to: CGPoint(x: r, y: h), control: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: l, y: h))
                p.move(to: CGPoint(x: w - l, y: h)); p.addLine(to: CGPoint(x: w - r, y: h))
                p.addQuadCurve(to: CGPoint(x: w, y: h - r), control: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w, y: h - l))
            }
            .stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .accessibilityIdentifier("douyin.touchpad.brackets")
    }
}




struct DYTouchSniffer: UIViewRepresentable {
    var onTouch: () -> Void
    func makeUIView(context: Context) -> SnifferView {
        let v = SnifferView(); v.isUserInteractionEnabled = false; v.onTouch = onTouch; return v
    }
    func updateUIView(_ v: SnifferView, context: Context) { v.onTouch = onTouch }

    final class SnifferView: UIView {
        var onTouch: () -> Void = {}
        private var recognizer: Recognizer?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let r = recognizer { r.view?.removeGestureRecognizer(r); recognizer = nil }
            guard let w = window else { return }
            let r = Recognizer(target: nil, action: nil)
            r.cancelsTouchesInView = false
            r.delaysTouchesBegan = false
            r.delaysTouchesEnded = false
            r.owner = self
            r.delegate = r
            w.addGestureRecognizer(r)
            recognizer = r
        }
    }


    final class Recognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        weak var owner: SnifferView?
        private var lastPing: CFTimeInterval = 0
        private func ping(_ touches: Set<UITouch>) {
            guard let o = owner, o.window != nil, touches.contains(where: { o.bounds.contains($0.location(in: o)) }) else { return }
            let now = CACurrentMediaTime()
            guard now - lastPing > 0.25 else { return }
            lastPing = now; o.onTouch()
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { ping(touches) }
        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { ping(touches) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { ping(touches); finish(event) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finish(event) }
        private func finish(_ event: UIEvent) {
            let left = (event.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
            if left.isEmpty { state = .failed }
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }
    }
}
