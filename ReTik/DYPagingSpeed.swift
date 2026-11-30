import SwiftUI
import UIKit


enum DYPagingSpeed: String, CaseIterable, Identifiable {
    static let key = "douyin_paging_speed_v1"
    case standard, fast, faster
    var id: String { rawValue }
    var title: String {
        switch self { case .standard: "标准（系统）"; case .fast: "快速"; case .faster: "更快" }
    }
    var duration: TimeInterval? {
        switch self { case .standard: nil; case .fast: 0.18; case .faster: 0.10 }
    }
    static func resolved(_ raw: String) -> Self { Self(rawValue: raw) ?? .standard }
}


struct DYPagingSpeedBridge: UIViewRepresentable {
    let ids: [String]
    @Binding var currentID: String?
    var jumpToken: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let fixedSpeed: DYPagingSpeed = .faster
    func makeUIView(context: Context) -> DYPagingSpeedHost {
        let view = DYPagingSpeedHost()
        view.selection = $currentID
        view.didSettle = { [weak view] id in
            guard let view, view.ids.contains(id), view.currentID != id else { return }
            view.currentID = id
            view.selection?.wrappedValue = id
        }
        return view
    }
    func updateUIView(_ view: DYPagingSpeedHost, context: Context) {
        view.selection = $currentID
        let listChanged = view.ids != ids
        if view.currentID != currentID { view.currentID = currentID }
        if listChanged {
            view.ids = ids
            view.listChanged()
        }
        if let jumpToken, view.jumpToken != jumpToken {
            view.jumpToken = jumpToken
            view.snapToCurrent()
        }
        view.duration = jumpToken != nil ? (reduceMotion ? 0.3 : Self.fixedSpeed.duration) : (reduceMotion ? nil : Self.fixedSpeed.duration)
        view.attachWhenReady()
    }
    static func dismantleUIView(_ view: DYPagingSpeedHost, coordinator: ()) { view.detach() }
}



@MainActor
enum DYPagerAdvance {
    private static var delegates: [WeakDelegate] = []
    private struct WeakDelegate { weak var value: DYPagingDelegate? }
    fileprivate static func register(_ d: DYPagingDelegate) {
        delegates.removeAll { $0.value == nil || $0.value === d }
        delegates.append(WeakDelegate(value: d))
    }

    static func request(from: String, to: String) -> Bool {


        if UIApplication.shared.applicationState != .active {
            DYLiveModel.log("DDAUTONEXT background → direct \(from.suffix(4))→\(to.suffix(4))")
            return false
        }
        delegates.removeAll { $0.value == nil }
        for d in delegates.reversed() {
            if let d = d.value, d.animateAdvance(from: from, to: to) { return true }
        }
        return false
    }
}

final class DYPagingSpeedHost: UIView {
    var duration: TimeInterval?
    var ids: [String] = []
    var currentID: String?
    var selection: Binding<String?>?
    var jumpToken: Int?
    var didSettle: (String) -> Void = { _ in }
    private var attachScheduled = false
    private var proxy: DYPagingDelegate?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { detach() } else { attachWhenReady() }
    }
    func attachWhenReady() {
        guard !attachScheduled else { return }
        attachScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.attachScheduled = false
            self.attach()
        }
    }
    private func attach() {
        guard window != nil else { return }
        var ancestor = superview
        while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
        guard let scroll = ancestor as? UIScrollView else { return }
        if proxy?.scroll !== scroll || (proxy != nil && scroll.delegate !== proxy) { detach() }
        guard let duration else { detach(); return }
        if let proxy { proxy.duration = duration; return }

        guard scroll.isPagingEnabled, !(scroll.delegate is DYPagingDelegate) else { return }
        let next = DYPagingDelegate(scroll: scroll, duration: duration,
            ids: { [weak self] in self?.ids ?? [] },
            currentID: { [weak self] in self?.currentID },
            didSettle: { [weak self] id in self?.didSettle(id) },
            willSettle: { [weak self] id in self?.didSettle(id) })
        proxy = next
        scroll.delegate = next
        DYPagerAdvance.register(next)
        if jumpToken != nil { next.snapToCurrent() }
        #if DEBUG
        ddWrite("DDPAGE attach duration=\(duration)")
        #endif
    }
    func reconcileAfterLayout() { proxy?.reconcileAfterLayout() }
    func snapToCurrent() { proxy?.snapToCurrent() }
    func listChanged() { proxy?.listChanged() }
    func detach() { proxy?.detach(); proxy = nil }
}





enum DYFeedPagingDecision {

    static let distanceFraction: CGFloat = 0.25



    static let flickVelocity: CGFloat = 0.35

    static let flickMinDistance: CGFloat = 16

    static let recentWindow: CFTimeInterval = 0.08




    static func step(dragged: CGFloat, velocity: CGFloat, pageHeight: CGFloat) -> Int {
        if abs(velocity) >= flickVelocity {

            guard abs(dragged) >= flickMinDistance, (dragged > 0) == (velocity > 0) else { return 0 }
            return velocity > 0 ? 1 : -1
        }
        let threshold = pageHeight * distanceFraction
        if dragged >= threshold { return 1 }
        if dragged <= -threshold { return -1 }
        return 0
    }




    static func effectiveVelocity(release: CGFloat, recent: CGFloat?) -> CGFloat {
        guard let recent, abs(recent) > abs(release) else { return release }
        if release != 0, (recent > 0) != (release > 0), abs(release) >= flickVelocity { return release }
        return recent
    }



    static func recentVelocity(_ samples: [(t: CFTimeInterval, y: CGFloat)],
                               window: CFTimeInterval = recentWindow) -> CGFloat? {
        guard let last = samples.last, samples.count >= 2 else { return nil }
        let base = samples.last(where: { $0.t <= last.t - window }) ?? samples[0]
        let dt = last.t - base.t
        guard dt >= 0.008 else { return nil }
        return (last.y - base.y) / CGFloat(dt * 1000)
    }
}



private final class DYPagingDisplayTarget: NSObject {
    weak var owner: DYPagingDelegate?
    @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
}


final class DYPagingDelegate: NSObject, UIScrollViewDelegate {
    weak var scroll: UIScrollView?
    private weak var original: UIScrollViewDelegate?
    var duration: TimeInterval
    private let ids: () -> [String]
    private let currentID: () -> String?
    private let didSettle: (String) -> Void
    private let willSettle: (String) -> Void
    private var targetID: String?
    private var targetIndex: Int?
    private var targetIDsSnapshot: [String] = []



    private var dragBaseID: String?
    private var dragStartY: CGFloat?

    private var dragSamples: [(t: CFTimeInterval, y: CGFloat)] = []


    private var expected: CGPoint?

    @MainActor static var settleEndsAt: CFTimeInterval = 0

    static let earlyStart: TimeInterval = 0.12
    private var earlyFired = false
    private var writing = false
    private var jumpFixes = 0

    private var blockedCount: [String: Int] = [:]
    private var target: CGPoint?
    private var start = CGPoint.zero
    private var startTime: CFTimeInterval = 0
    private var animationDuration: TimeInterval = 0
    private var link: CADisplayLink?
    private let displayTarget = DYPagingDisplayTarget()
    private var boundsObservation: NSKeyValueObservation?
    private var size = CGSize.zero

    init(scroll: UIScrollView, duration: TimeInterval, ids: @escaping () -> [String],
         currentID: @escaping () -> String?, didSettle: @escaping (String) -> Void,
         willSettle: @escaping (String) -> Void) {
        self.ids = ids; self.currentID = currentID; self.didSettle = didSettle; self.willSettle = willSettle
        self.scroll = scroll; self.original = scroll.delegate; self.duration = duration
        self.size = scroll.bounds.size
        super.init()
        displayTarget.owner = self
        scroll.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        boundsObservation = scroll.observe(\.bounds, options: [.new]) { [weak self] view, _ in
            guard let self, view.bounds.size != self.size else { return }
            self.size = view.bounds.size
            self.reconcileAfterLayout()
        }
    }
    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || original?.responds(to: selector) == true
    }
    override func forwardingTarget(for selector: Selector!) -> Any? { original }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        original?.scrollViewDidScroll?(scrollView)
        if scrollView.isDragging, link == nil { recordSample(scrollView) }
        guard link != nil, !writing, let e = expected, abs(scrollView.contentOffset.y - e.y) > 0.5 else { return }
        writing = true
        scrollView.setContentOffset(e, animated: false)
        writing = false
        jumpFixes += 1
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {

        dragBaseID = targetID ?? currentID()
        stop()
        dragStartY = scrollView.contentOffset.y
        dragSamples.removeAll(keepingCapacity: true)
        recordSample(scrollView)
        original?.scrollViewWillBeginDragging?(scrollView)
    }
    private func recordSample(_ scrollView: UIScrollView) {
        dragSamples.append((CACurrentMediaTime(), scrollView.contentOffset.y))

        if dragSamples.count > 64 { dragSamples.removeFirst(dragSamples.count - 32) }
    }
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        original?.scrollViewWillEndDragging?(scrollView, withVelocity: velocity,
                                            targetContentOffset: targetContentOffset)
        guard scrollView.isPagingEnabled, scrollView.bounds.height > 0,
              targetContentOffset.pointee.y.isFinite else { return }
        let items = ids()
        let h = scrollView.bounds.height
        let top = scrollView.adjustedContentInset.top
        let baseID = dragBaseID ?? currentID()
        let baseIndex = items.firstIndex(where: { $0 == baseID })
        let startY = dragStartY ?? scrollView.contentOffset.y
        let curIndex0 = baseIndex ?? Int(((startY + top) / h).rounded())



        let dragged = scrollView.contentOffset.y - startY
        recordSample(scrollView)
        let recent = DYFeedPagingDecision.recentVelocity(dragSamples)
        let v = DYFeedPagingDecision.effectiveVelocity(release: velocity.y, recent: recent)
        let step = DYFeedPagingDecision.step(dragged: dragged, velocity: v, pageHeight: h)
        var index = curIndex0 + step
        index = min(max(index, 0), max(items.count - 1, 0))
        DYLiveModel.log(String(format: "DDSWIPEDECIDE step=%d dragged=%.0f/%.0f v=%.2f release=%.2f recent=%@",
                               step, dragged, h, v, velocity.y, recent.map { String(format: "%.2f", $0) } ?? "-"))
        targetContentOffset.pointee.y = CGFloat(index) * h - top
        guard items.indices.contains(index) else { return }

        let curIndex = baseIndex ?? index
        if index > curIndex, !DYReadiness.isReady(items[index]) {
            let id = items[index]
            blockedCount[id, default: 0] += 1

            if blockedCount[id, default: 0] <= 3 {
                let curY = CGFloat(curIndex) * scrollView.bounds.height - scrollView.adjustedContentInset.top
                targetID = items[curIndex]
                targetIndex = curIndex
                targetIDsSnapshot = items
                target = CGPoint(x: scrollView.contentOffset.x, y: curY)
                targetContentOffset.pointee = scrollView.contentOffset
                DYLiveModel.log("DDBLOCK next=\(id.suffix(4)) 未就绪，弹回当前页 #\(blockedCount[id, default: 0])")
                return
            }
            DYLiveModel.log("DDFORCE next=\(id.suffix(4)) 拦了 3 次仍未就绪，放行")
        }
        targetID = items[index]
        targetIndex = index
        targetIDsSnapshot = items
        target = targetContentOffset.pointee

        targetContentOffset.pointee = scrollView.contentOffset
    }
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        original?.scrollViewDidEndDragging?(scrollView, willDecelerate: decelerate)
        guard target != nil else { return }
        start = scrollView.contentOffset; startTime = CACurrentMediaTime()
        expected = start; jumpFixes = 0; earlyFired = false

        if let t = target {
            let remain = abs(t.y - scrollView.contentOffset.y) / max(scrollView.bounds.height, 1)

            animationDuration = 0.16 + 0.06 * Double(min(remain, 1))
        } else { animationDuration = duration }
        let next = CADisplayLink(target: displayTarget, selector: #selector(DYPagingDisplayTarget.tick(_:)))
        link = next; next.add(to: .main, forMode: .common)

        if let id = targetID, id != currentID() {
            DYSwipeProbe.lift(); DYSwipeProbe.mark("lift(\(id.suffix(4)))")

            if let from = currentID() { DDAudioFloor.revoke(from: from, to: id) }
        } else {
            DYLiveModel.log("DDSWIPESKIP target=\(targetID?.suffix(4) ?? "-") cur=\(currentID()?.suffix(4) ?? "-")")

            DDAudioFloor.cancel("bounce")
        }
    }
    @objc private func panChanged(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .cancelled || gesture.state == .failed {

            DDAudioFloor.cancel("gesture-\(gesture.state == .cancelled ? "cancelled" : "failed")")
            reconcileAfterLayout()
        }
    }
    func tick(_ displayLink: CADisplayLink) {
        guard let scroll, let capturedTarget = target, let targetID,
              let index = targetIndex, targetIDsSnapshot.indices.contains(index), targetIDsSnapshot[index] == targetID,
              scroll.delegate === self,
              !scroll.isDragging, scroll.window != nil else {

            if let s = self.scroll, !s.isDragging { DDAudioFloor.cancel("settle-abort") }
            stop(); return
        }

        let target = CGPoint(x: capturedTarget.x,
                             y: CGFloat(index) * scroll.bounds.height - scroll.adjustedContentInset.top)
        let fraction = min(1, max(0, (CACurrentMediaTime() - startTime) / animationDuration))
        if Self.earlyStart > 0, !earlyFired, CACurrentMediaTime() - startTime >= animationDuration - Self.earlyStart {
            earlyFired = true
            Self.settleEndsAt = startTime + animationDuration
            DYLiveModel.log("DDSETTLE-EARLY \(targetID.suffix(6)) 剩 \(Int(Self.earlyStart * 1000))ms 起播")
            DDAudioFloor.commit(targetID, via: "settle-early")
            didSettle(targetID)
        }
        let progress = 1 - pow(1 - fraction, 3)
        let p = CGPoint(x: start.x + (target.x - start.x) * progress,
                        y: start.y + (target.y - start.y) * progress)
        expected = p
        writing = true
        scroll.setContentOffset(p, animated: false)
        writing = false
        if fraction >= 1 {
            if jumpFixes > 0 { DYLiveModel.log("DDJUMPFIX 收尾期间拦下外部跳位 \(jumpFixes) 次") }
            stop()

            #if DEBUG
            ddWrite("DDPAGE settle id=\(targetID) ms=\(Int((CACurrentMediaTime() - startTime) * 1000))")
            #endif
            DYLiveModel.log("DDSETTLE \(targetID.suffix(6)) 停住 \(Int((CACurrentMediaTime() - startTime) * 1000))ms")

            DDAudioFloor.commit(targetID, via: "settle")
            didSettle(targetID)
        }
    }


    @MainActor
    func animateAdvance(from: String, to: String) -> Bool {
        let items = ids()
        guard let scroll, scroll.delegate === self, scroll.window != nil, !scroll.isDragging,
              link == nil, currentID() == from, let index = items.firstIndex(of: to) else { return false }
        let y = CGFloat(index) * scroll.bounds.height - scroll.adjustedContentInset.top
        targetID = to
        targetIndex = index
        targetIDsSnapshot = items
        target = CGPoint(x: scroll.contentOffset.x, y: y)
        start = scroll.contentOffset; startTime = CACurrentMediaTime()
        expected = start; jumpFixes = 0; earlyFired = false

        animationDuration = 0.34
        let next = CADisplayLink(target: displayTarget, selector: #selector(DYPagingDisplayTarget.tick(_:)))
        link = next; next.add(to: .main, forMode: .common)
        DYLiveModel.log("DDAUTONEXT slide \(from.suffix(4))→\(to.suffix(4))")
        return true
    }



    func listChanged() {
        let items = ids()
        if link != nil, let targetID, let index = items.firstIndex(of: targetID) {
            targetIndex = index
            targetIDsSnapshot = items
            DYLiveModel.log("DDLISTKEEP 收尾中列表更新，继续滑到 \(targetID.suffix(4))")
            return
        }
        reconcileAfterLayout()
    }
    func reconcileAfterLayout() {

        if link != nil { DDAudioFloor.cancel("reconcile") }
        stop()
        DispatchQueue.main.async { [weak self] in
            guard let self, let scroll = self.scroll, scroll.delegate === self,
                  !scroll.isDragging, let id = self.currentID(),
                  let index = self.ids().firstIndex(of: id) else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x,
                y: CGFloat(index) * scroll.bounds.height - scroll.adjustedContentInset.top), animated: false)
        }
    }
    func snapToCurrent() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.link == nil, let scroll = self.scroll, scroll.delegate === self,
                  !scroll.isDragging, !scroll.isDecelerating, let id = self.currentID(),
                  let index = self.ids().firstIndex(of: id), scroll.bounds.height > 0 else { return }
            let y = CGFloat(index) * scroll.bounds.height - scroll.adjustedContentInset.top
            guard abs(scroll.contentOffset.y - y) > 0.5 else { return }
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
    }
    private func stop() { link?.invalidate(); link = nil; target = nil; targetID = nil; targetIndex = nil; targetIDsSnapshot = []; expected = nil }
    func detach() {

        if link != nil || target != nil { DDAudioFloor.cancel("detach") }
        stop()
        boundsObservation?.invalidate(); boundsObservation = nil
        guard let scroll else { return }
        scroll.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
        if scroll.delegate === self {
            scroll.delegate = original

            if !scroll.isDragging, let id = currentID(), let index = ids().firstIndex(of: id) {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x,
                    y: CGFloat(index) * scroll.bounds.height - scroll.adjustedContentInset.top), animated: false)
            }
        }
    }
    deinit { link?.invalidate() }
}
