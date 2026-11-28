import SwiftUI
import QuartzCore


















enum DYDanmakuStyle {

    static let fontSize: CGFloat = 17
    static let laneHeight: CGFloat = 32


    static func travelSeconds(width: CGFloat, screen: CGFloat) -> Double {
        let ratio = Double(max(0, min(1, width / max(screen * 0.6, 1))))
        return 8.5 - 2.5 * ratio
    }

    static let gap: CGFloat = 24

    static let maxDelay: Double = 2.5
}


private struct DYFlying {
    let id: String
    let layer: CALayer
    let width: CGFloat
    let lane: Int
    let born: Double
    let speed: CGFloat
    let screen: CGFloat
    func x(at t: Double) -> CGFloat { screen - CGFloat(t - born) * speed }

    func tailX(at t: Double) -> CGFloat { x(at: t) + width }
}

final class DYDanmakuEngineView: UIView {
    private let clip = CALayer()
    private var queue: [DYDanmaku] = []
    private var queued = Set<String>()
    private var cursor = 0
    private var done = Set<String>()
    private var flying: [DYFlying] = []
    private var pool: [CALayer] = []
    private var images: [String: CGImage] = [:]
    private var sizes: [String: CGSize] = [:]
    private var lastShown: [String: Double] = [:]
    private var link: CADisplayLink?
    private var clock = DYDanmakuClock()
    private var lanes = 0
    private var lastT: Double = -1
    private var deduplicate = true
    private var maxPerSecond = 4
    private var spawnedAt: [Double] = []
    private var mergedCount = -1
    private var mergedFirstID = ""
    private var mergedLastID = ""
    private var mergedLastOffset = -1.0

    private var lastTS: CFTimeInterval = 0
    private var gaps: [Double] = []
    private var maxOn = 0
    private var spawned = 0
    private var dropped = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clip.masksToBounds = true
        layer.addSublayer(clip)
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(items: [DYDanmaku], clock c: DYDanmakuClock, regionTop: CGFloat, regionHeight: CGFloat,
                lanes l: Int, density: DYDanmakuPolicy.Density, deduplicate dd: Bool) {
        let jumped = c.epoch != clock.epoch
        clock = c
        lanes = l
        deduplicate = dd
        maxPerSecond = density.maxPerSecond * 3
        CATransaction.begin(); CATransaction.setDisableActions(true)
        clip.frame = CGRect(x: 0, y: regionTop, width: bounds.width, height: regionHeight)
        CATransaction.commit()
        merge(items)
        if jumped { restart(at: clock.now(Date())) }
        if clock.playing && hasWork { start() } else { stop() }
        render(clock.now(Date()))
    }


    private var hasWork: Bool { !flying.isEmpty || cursor < queue.count }


    private func merge(_ items: [DYDanmaku]) {
        let firstID = items.first?.id ?? ""
        let lastID = items.last?.id ?? ""
        let lastOffset = items.last?.offset ?? -1
        guard items.count != mergedCount || firstID != mergedFirstID || lastID != mergedLastID || lastOffset != mergedLastOffset else { return }
        mergedCount = items.count
        mergedFirstID = firstID
        mergedLastID = lastID
        mergedLastOffset = lastOffset
        let fresh = items.filter { $0.offset.isFinite && $0.offset >= 0 && !$0.id.isEmpty && !queued.contains($0.id) }
        guard !fresh.isEmpty else { return }
        for d in fresh { queued.insert(d.id) }
        let resumeFrom = cursor < queue.count ? queue[cursor].offset : (lastT >= 0 ? lastT : 0)
        queue = (queue + fresh).sorted { $0.offset == $1.offset ? $0.id < $1.id : $0.offset < $1.offset }
        cursor = queue.firstIndex { $0.offset >= resumeFrom } ?? queue.count
    }


    private func restart(at t: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for f in flying { f.layer.removeFromSuperlayer(); pool.append(f.layer) }
        CATransaction.commit()
        flying.removeAll()
        spawnedAt.removeAll()
        lastShown.removeAll()
        done.removeAll()

        cursor = queue.firstIndex { $0.offset >= t } ?? queue.count
        lastT = t
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stop() } else if clock.playing && hasWork { start() }
    }

    private func start() {
        guard link == nil, window != nil, !DDPerfExperiment.off("DANMAKU") else { return }
        let l = CADisplayLink(target: DYDanmakuEngineTick(self), selector: #selector(DYDanmakuEngineTick.tick(_:)))

        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        l.preferredFrameRateRange = hot ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                                        : CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        lastTS = 0
    }

    func stop() {
        #if DEBUG
        if link != nil { DDDanmakuIdleStat.stops += 1 }
        #endif
        link?.invalidate(); link = nil
    }

    #if DEBUG
    static var idleStops: Int { DDDanmakuIdleStat.stops }
    #else
    static var idleStops: Int { -1 }
    #endif
    private var wakeToken = 0
    private func scheduleWake(after seconds: Double) {
        wakeToken &+= 1
        let token = wakeToken
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, seconds)) { [weak self] in
            guard let self, token == self.wakeToken, self.clock.playing, self.window != nil else { return }
            self.start()
        }
    }

    fileprivate func tick(_ l: CADisplayLink) {
        if lastTS > 0 {
            gaps.append(l.timestamp - lastTS)
            if gaps.count >= 480 {
                let avg = gaps.reduce(0, +) / Double(gaps.count)
                let over = gaps.filter { $0 > 0.02 }.count
                let p95 = gaps.sorted()[Int(Double(gaps.count) * 0.95)]
                DYLiveModel.log("DDDMFRAME idleStops=\(Self.idleStops) fps=\(Int(1 / max(avg, 0.001))) p95=\(Int(p95 * 1000))ms over20ms=\(over)/\(gaps.count) maxOnScreen=\(maxOn) spawned=\(spawned) dropped=\(dropped) queue=\(queue.count - cursor) engine=live")
                gaps.removeAll(); maxOn = 0; spawned = 0; dropped = 0
            }
        }
        lastTS = l.timestamp
        let lead = l.targetTimestamp - CACurrentMediaTime()
        render(clock.now(Date().addingTimeInterval(max(0, lead))))
    }

    private func render(_ t: Double) {
        let w = bounds.width
        guard w > 0 else { return }

        if lastT >= 0, t + 0.5 < lastT { restart(at: t) }
        lastT = t
        CATransaction.begin(); CATransaction.setDisableActions(true)
        spawn(upTo: t, screen: w)
        var keep: [DYFlying] = []
        keep.reserveCapacity(flying.count)
        for f in flying {
            let x = f.x(at: t)
            if x + f.width < 0 {
                f.layer.removeFromSuperlayer(); pool.append(f.layer)
                continue
            }
            let s = f.layer.contentsScale
            f.layer.position = CGPoint(x: (x * s).rounded() / s, y: CGFloat(f.lane) * DYDanmakuStyle.laneHeight)
            keep.append(f)
        }
        flying = keep
        maxOn = max(maxOn, flying.count)
        CATransaction.commit()

        if flying.isEmpty {
            if cursor >= queue.count { stop() }
            else {
                let wait = (queue[cursor].offset - t) / max(clock.rate, 0.1)
                if wait > 0.4 { stop(); scheduleWake(after: wait - 0.15) }
            }
        }
    }


    private func spawn(upTo t: Double, screen: CGFloat) {
        guard lanes > 0 else { cursor = queue.count; return }
        spawnedAt.removeAll { t - $0 > 1 }
        while cursor < queue.count, queue[cursor].offset <= t {
            let d = queue[cursor]
            cursor += 1
            if done.contains(d.id) { continue }
            if t - d.offset > DYDanmakuStyle.maxDelay { done.insert(d.id); dropped += 1; continue }
            let key = DYDanmakuPolicy.normalized(d.text)
            if key.isEmpty { continue }
            if deduplicate, let last = lastShown[key], d.offset - last < 10 { done.insert(d.id); continue }
            if spawnedAt.count >= maxPerSecond { cursor -= 1; break }
            let size = measure(d)
            let travel = DYDanmakuStyle.travelSeconds(width: size.width, screen: screen)
            let speed = (screen + size.width) / CGFloat(travel)
            guard let lane = freeLane(at: t, width: size.width, speed: speed, screen: screen) else {

                cursor -= 1
                break
            }
            let layer = pool.popLast() ?? CALayer()
            layer.anchorPoint = .zero
            layer.contentsScale = UIScreen.main.scale
            layer.contents = image(for: d)
            layer.bounds = CGRect(origin: .zero, size: size)
            layer.position = CGPoint(x: screen, y: CGFloat(lane) * DYDanmakuStyle.laneHeight)
            clip.addSublayer(layer)
            flying.append(DYFlying(id: d.id, layer: layer, width: size.width, lane: lane, born: t, speed: speed, screen: screen))
            lastShown[key] = d.offset
            done.insert(d.id)
            spawnedAt.append(t)
            spawned += 1
        }
    }


    private func freeLane(at t: Double, width: CGFloat, speed: CGFloat, screen: CGFloat) -> Int? {
        var lastOn = [DYFlying?](repeating: nil, count: lanes)
        for f in flying where f.lane < lanes {
            if let cur = lastOn[f.lane], cur.born >= f.born { continue }
            lastOn[f.lane] = f
        }
        for lane in 0..<lanes {
            guard let prev = lastOn[lane] else { return lane }
            let tail = prev.tailX(at: t)
            guard tail + DYDanmakuStyle.gap <= screen else { continue }
            if speed > prev.speed {

                let prevExit = Double((prev.x(at: t) + prev.width) / prev.speed)
                let catchUp = Double((screen - tail - DYDanmakuStyle.gap) / (speed - prev.speed))
                if catchUp < prevExit { continue }
            }
            return lane
        }
        return nil
    }

    private func measure(_ d: DYDanmaku) -> CGSize {
        if let s = sizes[d.id] { return s }
        _ = image(for: d)
        return sizes[d.id] ?? CGSize(width: 60, height: DYDanmakuStyle.laneHeight)
    }

    private func image(for d: DYDanmaku) -> CGImage? {
        if let i = images[d.id] { return i }
        if images.count > 800 { images.removeAll(); sizes.removeAll() }
        let font = UIFont.systemFont(ofSize: DYDanmakuStyle.fontSize, weight: .semibold)
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = CGSize(width: 0, height: 1)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.white.withAlphaComponent(0.95), .shadow: shadow,
        ]
        let text = d.text as NSString
        let size = text.size(withAttributes: attrs)
        let pad: CGFloat = 3
        let box = CGSize(width: ceil(size.width) + pad * 2, height: ceil(size.height) + pad * 2)
        let fmt = UIGraphicsImageRendererFormat.preferred()
        fmt.opaque = false
        let img = UIGraphicsImageRenderer(size: box, format: fmt).image { _ in
            text.draw(at: CGPoint(x: pad, y: pad), withAttributes: attrs)
        }
        images[d.id] = img.cgImage
        sizes[d.id] = box
        return img.cgImage
    }
}


private final class DYDanmakuEngineTick: NSObject {
    weak var view: DYDanmakuEngineView?
    init(_ v: DYDanmakuEngineView) { view = v }
    @objc func tick(_ l: CADisplayLink) {
        guard let view else { l.invalidate(); return }
        MainActor.assumeIsolated { view.tick(l) }
    }
}

struct DYDanmakuLiveSurface: UIViewRepresentable {
    let items: [DYDanmaku]
    let clock: DYDanmakuClock
    let regionTop: CGFloat
    let regionHeight: CGFloat
    let lanes: Int
    let density: DYDanmakuPolicy.Density
    let deduplicate: Bool

    func makeUIView(context: Context) -> DYDanmakuEngineView { DYDanmakuEngineView() }
    func updateUIView(_ v: DYDanmakuEngineView, context: Context) {
        v.update(items: items, clock: clock, regionTop: regionTop, regionHeight: regionHeight,
                 lanes: lanes, density: density, deduplicate: deduplicate)
    }
    static func dismantleUIView(_ v: DYDanmakuEngineView, coordinator: ()) { v.stop() }
}

#if DEBUG
enum DDDanmakuIdleStat { static var stops = 0 }
#endif
