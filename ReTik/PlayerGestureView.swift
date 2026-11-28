import SwiftUI
import UIKit







struct PlayerGestureView: UIViewRepresentable {
    var onSingleTap: () -> Void
    var onDoubleTap: (CGFloat, CGFloat) -> Void
    var onLongPress: (Bool) -> Void

    var onLongPressLock: () -> Void = {}

    var onLongPressUnlock: () -> Void = {}
    var onContextMenu: (() -> Void)? = nil
    var onSeekBegan: () -> Void
    var onSeekChanged: (CGFloat, CGFloat) -> Void
    var onSeekEnded: () -> Void
    var onEdgeChanged: (CGFloat) -> Void = { _ in }
    var onEdgeEnded: (CGFloat, CGFloat, CGFloat) -> Void = { _, _, _ in }

    var verticalFirst = false

    var onHorizontalSwipe: ((Bool) -> Void)? = nil

    var onHorizontalDrag: ((CGFloat, CGFloat) -> Void)? = nil

    var onHorizontalDragEnd: ((CGFloat, CGFloat, CGFloat, Bool) -> Void)? = nil

    var onPinchBegan: () -> Void = {}
    var onPinchChanged: (CGFloat) -> Void = { _ in }

    var onPinchEnded: (CGFloat) -> Void = { _ in }

    var onPinchCancelled: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "douyin.video.gestures"
        v.isUserInteractionEnabled = true
        let c = context.coordinator
        c.view = v

        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleSingle(_:)))
        single.numberOfTapsRequired = 1
        single.delegate = c

        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.handleDouble(_:)))
        double.numberOfTapsRequired = 2
        double.delegate = c
        single.require(toFail: double)

        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.handleLong(_:)))
        long.minimumPressDuration = DYBoostTiming.holdSeconds


        long.allowableMovement = 12
        long.delegate = c
        c.long = long

        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = c
        pan.maximumNumberOfTouches = 1
        c.pan = pan


        let edge = UIScreenEdgePanGestureRecognizer(target: c, action: #selector(Coordinator.handleEdge(_:)))
        edge.edges = .left
        edge.delegate = c
        c.edge = edge
        pan.require(toFail: edge)

        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = c
        c.pinch = pinch
        v.addGestureRecognizer(pinch)
        v.addGestureRecognizer(single)
        v.addGestureRecognizer(double)
        v.addGestureRecognizer(long)
        v.addGestureRecognizer(pan)
        v.addGestureRecognizer(edge)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PlayerGestureView
        weak var view: UIView?
        weak var pan: UIPanGestureRecognizer?
        weak var edge: UIScreenEdgePanGestureRecognizer?
        weak var long: UILongPressGestureRecognizer?
        weak var pinch: UIPinchGestureRecognizer?
        private var pressStartY: CGFloat = 0
        private var pressLocked = false
        private var pressOpensMenu = false
        private var lastLongEnd = Date.distantPast
        private var longActive = false
        private weak var frozenScroll: UIScrollView?
        init(_ p: PlayerGestureView) { parent = p }

        @objc func handleSingle(_ g: UITapGestureRecognizer) {

            if longActive || Date().timeIntervalSince(lastLongEnd) < 0.8 { return }
            parent.onSingleTap()
        }

        @objc func handleDouble(_ g: UITapGestureRecognizer) {
            guard let v = view else { return }
            parent.onDoubleTap(g.location(in: v).x, v.bounds.width)
        }

        @objc func handleLong(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began:

                longActive = true
                g.allowableMovement = .greatestFiniteMagnitude
                pressStartY = g.location(in: view).y; pressLocked = false

                var p = view?.superview
                while let x = p, !(x is UIScrollView) { p = x.superview }
                if let sv = p as? UIScrollView { sv.panGestureRecognizer.isEnabled = false; frozenScroll = sv }


                let coordinateView: UIView? = view?.window ?? view
                let fraction = g.location(in: coordinateView).x / max(coordinateView?.bounds.width ?? 1, 1)
                pressOpensMenu = parent.onContextMenu != nil && (0.3...0.7).contains(fraction)
                if pressOpensMenu {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    parent.onContextMenu?()
                } else {
                    #if DEBUG
                    DYGestureDiagnostics.shared.boostStarts += 1
                    #endif
                    parent.onLongPress(true)
                }
            case .changed:
                guard !pressOpensMenu else { return }
                let dy = g.location(in: view).y - pressStartY
                if !pressLocked, abs(dy) > 50 {
                    pressLocked = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if dy > 0 { parent.onLongPressLock() } else { parent.onLongPressUnlock() }
                }
            case .ended, .cancelled, .failed:
                g.allowableMovement = 12
                frozenScroll?.panGestureRecognizer.isEnabled = true; frozenScroll = nil
                pressLocked = false
                if longActive { lastLongEnd = Date() }
                longActive = false
                if !pressOpensMenu { parent.onLongPress(false) }
                pressOpensMenu = false
            default: break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:

                long?.isEnabled = false
                pan?.isEnabled = false
                var ancestor = view?.superview
                while let current = ancestor, !(current is UIScrollView) { ancestor = current.superview }
                if let scroll = ancestor as? UIScrollView {
                    scroll.panGestureRecognizer.isEnabled = false
                    frozenScroll = scroll
                }
                parent.onPinchBegan()
                parent.onPinchChanged(gesture.scale)
            case .changed:
                parent.onPinchChanged(gesture.scale)
            case .ended:
                parent.onPinchEnded(gesture.scale)
                restoreAfterPinch()
            case .cancelled, .failed:
                parent.onPinchCancelled()
                restoreAfterPinch()
            default: break
            }
        }

        private func restoreAfterPinch() {
            long?.isEnabled = true
            pan?.isEnabled = true
            frozenScroll?.panGestureRecognizer.isEnabled = true
            frozenScroll = nil
        }

        @objc func handleEdge(_ g: UIScreenEdgePanGestureRecognizer) {
            guard let v = view else { return }
            let dx = g.translation(in: v).x
            switch g.state {
            case .began:
                parent.onEdgeChanged(0)
            case .changed:
                parent.onEdgeChanged(max(0, dx))
            case .ended, .cancelled, .failed:
                parent.onEdgeEnded(max(0, dx), g.velocity(in: v).x, v.bounds.width)
            default: break
            }
        }

        @objc func handlePan(_ g: UIPanGestureRecognizer) {
            guard let v = view else { return }
            if parent.onHorizontalDrag != nil || parent.onHorizontalDragEnd != nil {
                let dx = g.translation(in: v).x
                let width = max(v.bounds.width, 1)
                switch g.state {
                case .began, .changed:
                    parent.onHorizontalDrag?(dx, width)
                case .ended:
                    let predicted = dx + g.velocity(in: v).x * 0.2
                    parent.onHorizontalDragEnd?(dx, predicted, width, false)
                case .cancelled, .failed:
                    parent.onHorizontalDragEnd?(0, 0, width, true)
                default: break
                }
                return
            }
            if let navigate = parent.onHorizontalSwipe {
                guard g.state == .ended else { return }
                let dx = g.translation(in: v).x
                let velocity = g.velocity(in: v).x

                guard abs(dx) >= min(max(40, v.bounds.width * 0.12), 56)
                    || (abs(dx) > 20 && abs(velocity) > 650) else { return }
                navigate(dx < 0)
                return
            }
            switch g.state {
            case .began: parent.onSeekBegan()
            case .changed: parent.onSeekChanged(g.translation(in: v).x, v.bounds.width)
            case .ended, .cancelled, .failed: parent.onSeekEnded()
            default: break
            }
        }




        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            if g is UIPinchGestureRecognizer { return true }
            if let pinch, pinch.state == .began || pinch.state == .changed { return false }
            if g === long {
                if let pan, pan.state == .began || pan.state == .changed { return false }
                var ancestor = view?.superview
                while let current = ancestor {
                    if let scroll = current as? UIScrollView,
                       scroll.isDragging || scroll.panGestureRecognizer.state == .began || scroll.panGestureRecognizer.state == .changed {
                        return false
                    }
                    ancestor = current.superview
                }
            }
            if g is UIScreenEdgePanGestureRecognizer {
                return parent.onHorizontalSwipe == nil && parent.onHorizontalDrag == nil
            }
            guard let pg = g as? UIPanGestureRecognizer, let v = view else { return true }

            if let l = long, l.state == .began || l.state == .changed { return false }
            let vel = pg.velocity(in: v)

            let start = pg.location(in: v)
            if start.y > v.bounds.height - 64 { return false }

            var d = vel
            if abs(d.x) < 1, abs(d.y) < 1 { d = pg.translation(in: v) }
            if abs(d.x) < 0.5, abs(d.y) < 0.5 { return false }
            if parent.verticalFirst {

                return abs(d.x) > abs(d.y) * 1.2
            }

            return abs(d.x) * 1.5 >= abs(d.y)
        }



        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            if g is UIPinchGestureRecognizer || other is UIPinchGestureRecognizer { return false }
            if let pg = pan, pg.state == .began || pg.state == .changed {
                return false
            }
            return true
        }
    }
}

#if DEBUG


@Observable final class DYGestureDiagnostics {
    static let shared = DYGestureDiagnostics()
    var boostStarts = 0
}
#endif
