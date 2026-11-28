import CoreGraphics



enum DYLiveHingeStatus: Equatable {
    case unsupported
    case closed
    case partiallyOpen
    case fullyOpen
}

struct DYLiveDivision: Equatable {
    var frame: CGRect
    var isActive: Bool
}

enum DYLiveStreamOrientation: Equatable {
    case unknown
    case portrait
    case landscape
}

enum DYLiveAdaptiveLayout: Equatable {

    case existing

    case layoutA

    case layoutB
}

struct DYLiveAdaptiveDecision: Equatable {
    var layout: DYLiveAdaptiveLayout
    var video: CGRect
    var interaction: CGRect
}


struct DYLiveAdaptiveMemory: Equatable {
    var decision: DYLiveAdaptiveDecision
    var bounds: CGRect

    static let empty = DYLiveAdaptiveMemory(
        decision: DYLiveAdaptiveDecision(layout: .existing, video: .zero, interaction: .zero),
        bounds: .zero)
}

enum DYLiveAdaptiveLayoutEngine {

    static let orientationRatio: CGFloat = 1.2

    static let hingeAspect: CGFloat = 2

    static let hingeSpan: CGFloat = 0.6

    static let hingeThickness: CGFloat = 0.4

    static let minimumPane: CGFloat = 0.2

    static func orientation(videoSize: CGSize?) -> DYLiveStreamOrientation {
        guard let videoSize else { return .unknown }
        let width = videoSize.width
        let height = videoSize.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return .unknown }
        if width >= height * orientationRatio { return .landscape }
        if height >= width * orientationRatio { return .portrait }
        return .unknown
    }

    static func decide(
        bounds: CGRect,
        status: DYLiveHingeStatus,
        divisions: [DYLiveDivision],
        videoSize: CGSize?
    ) -> DYLiveAdaptiveDecision {
        let bounds = bounds.standardized
        guard usable(bounds) else {
            return DYLiveAdaptiveDecision(layout: .existing, video: .zero, interaction: .zero)
        }
        let full = DYLiveAdaptiveDecision(layout: .existing, video: bounds, interaction: bounds)
        guard status == .partiallyOpen, let band = hingeBand(in: bounds, divisions: divisions) else {
            return full
        }
        switch band.axis {
        case .tabletop:
            guard orientation(videoSize: videoSize) == .landscape,
                  let panes = split(bounds, band: band.frame, axis: .tabletop) else { return full }
            return DYLiveAdaptiveDecision(layout: .layoutA, video: panes.video, interaction: panes.interaction)
        case .book:
            guard let panes = split(bounds, band: band.frame, axis: .book) else { return full }
            return DYLiveAdaptiveDecision(layout: .layoutB, video: panes.video, interaction: panes.interaction)
        }
    }



    static func manualSplit(bounds: CGRect, videoSize: CGSize?) -> DYLiveAdaptiveDecision {
        let bounds = bounds.standardized
        let full = DYLiveAdaptiveDecision(layout: .existing, video: bounds, interaction: bounds)
        guard usable(bounds) else { return full }
        let aspect: CGFloat = {
            guard let v = videoSize, v.width.isFinite, v.height.isFinite, v.width > 1, v.height > 1 else { return 0 }
            return v.width / v.height
        }()
        if orientation(videoSize: videoSize) == .landscape, bounds.height >= bounds.width {
            let wanted = bounds.width / aspect + 56
            let h = min(max(wanted, bounds.height * 0.35), bounds.height * 0.65)
            return DYLiveAdaptiveDecision(
                layout: .layoutA,
                video: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: h),
                interaction: CGRect(x: bounds.minX, y: bounds.minY + h, width: bounds.width, height: bounds.height - h))
        }
        let wanted = aspect > 0 ? bounds.height * aspect : bounds.width * 0.55
        let w = min(max(wanted, bounds.width * 0.35), bounds.width * 0.65)
        return DYLiveAdaptiveDecision(
            layout: .layoutB,
            video: CGRect(x: bounds.minX, y: bounds.minY, width: w, height: bounds.height),
            interaction: CGRect(x: bounds.minX + w, y: bounds.minY, width: bounds.width - w, height: bounds.height))
    }



    static func hingePanes(bounds: CGRect, divisions: [DYLiveDivision]) -> (first: CGRect, second: CGRect, book: Bool)? {
        let bounds = bounds.standardized
        guard usable(bounds), let band = hingeBand(in: bounds, divisions: divisions),
              let panes = split(bounds, band: band.frame, axis: band.axis) else { return nil }
        return (panes.video, panes.interaction, band.axis == .book)
    }


    static func interactionSurface(video: CGRect, interaction: CGRect, book: Bool) -> CGRect {
        if book {
            let edge = (video.maxX + interaction.minX) / 2
            return CGRect(x: edge, y: interaction.minY, width: interaction.maxX - edge, height: interaction.height)
        }
        let edge = (video.maxY + interaction.minY) / 2
        return CGRect(x: interaction.minX, y: edge, width: interaction.width, height: interaction.maxY - edge)
    }


    static func videoCommentPanes(video: CGRect, panel: CGRect, book: Bool) -> (video: CGRect, panel: CGRect) {
        let panel = interactionSurface(video: video, interaction: panel, book: book)
        let video = CGRect(origin: video.origin, size: CGSize(
            width: book ? panel.minX - video.minX : video.width,
            height: book ? video.height : panel.minY - video.minY
        ))
        return (video, panel)
    }

    static func occupiesDisplay(scene: CGRect, display: CGRect) -> Bool {
        abs(scene.minX - display.minX) <= 1 && abs(scene.minY - display.minY) <= 1
            && abs(scene.maxX - display.maxX) <= 1 && abs(scene.maxY - display.maxY) <= 1
    }


    static func presentationSize(ready: Bool, videoSize: CGSize) -> CGSize? {
        guard ready else { return nil }
        guard videoSize.width.isFinite, videoSize.height.isFinite, videoSize.width > 0, videoSize.height > 0 else { return nil }
        return videoSize
    }


    static func acceptedSize(
        current: CGSize,
        sample: CGSize,
        generation: Int,
        callbackGeneration: Int,
        playerIsCurrent: Bool
    ) -> CGSize? {
        guard playerIsCurrent, generation == callbackGeneration else { return nil }
        guard sample.width.isFinite, sample.height.isFinite, sample.width > 1, sample.height > 1 else { return nil }
        guard sample != current else { return nil }
        return sample
    }


    static func hingeIsTransient(bounds: CGRect, status: DYLiveHingeStatus, divisions: [DYLiveDivision]) -> Bool {
        status == .partiallyOpen && hingeBand(in: bounds.standardized, divisions: divisions) == nil
    }


    static func stabilize(
        previous: DYLiveAdaptiveMemory,
        proposed: DYLiveAdaptiveDecision,
        status: DYLiveHingeStatus,
        bounds: CGRect,
        divisions: [DYLiveDivision]
    ) -> DYLiveAdaptiveMemory {
        let bounds = bounds.standardized
        let hold = hingeIsTransient(bounds: bounds, status: status, divisions: divisions)
            && previous.decision.layout != .existing
            && previous.bounds.standardized == bounds
        if hold { return previous }
        return DYLiveAdaptiveMemory(decision: proposed, bounds: bounds)
    }

    private enum Axis {
        case tabletop
        case book
    }

    private struct Band {
        var axis: Axis
        var frame: CGRect
    }

    private static func usable(_ bounds: CGRect) -> Bool {
        bounds.origin.x.isFinite && bounds.origin.y.isFinite
            && bounds.width.isFinite && bounds.height.isFinite
            && bounds.width > 0 && bounds.height > 0
    }

    private static func hingeBand(in bounds: CGRect, divisions: [DYLiveDivision]) -> Band? {
        let active = divisions.filter { region in
            let frame = region.frame.standardized
            return region.isActive
                && frame.origin.x.isFinite && frame.origin.y.isFinite
                && frame.width.isFinite && frame.height.isFinite
                && frame.width > 0 && frame.height > 0
        }
        guard active.count == 1 else { return nil }
        let clipped = active[0].frame.standardized.intersection(bounds)
        guard clipped.width > 0, clipped.height > 0 else { return nil }
        if clipped.width >= clipped.height * hingeAspect,
           clipped.width >= bounds.width * hingeSpan,
           clipped.height <= bounds.height * hingeThickness {
            return Band(axis: .tabletop, frame: clipped)
        }
        if clipped.height >= clipped.width * hingeAspect,
           clipped.height >= bounds.height * hingeSpan,
           clipped.width <= bounds.width * hingeThickness {
            return Band(axis: .book, frame: clipped)
        }
        return nil
    }

    private static func split(_ bounds: CGRect, band: CGRect, axis: Axis) -> (video: CGRect, interaction: CGRect)? {
        switch axis {
        case .tabletop:
            let video = CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: band.minY - bounds.minY)
            let interaction = CGRect(x: bounds.minX, y: band.maxY, width: bounds.width, height: bounds.maxY - band.maxY)
            guard pane(video.height, of: bounds.height), pane(interaction.height, of: bounds.height) else { return nil }
            return (video, interaction)
        case .book:
            let video = CGRect(x: bounds.minX, y: bounds.minY, width: band.minX - bounds.minX, height: bounds.height)
            let interaction = CGRect(x: band.maxX, y: bounds.minY, width: bounds.maxX - band.maxX, height: bounds.height)
            guard pane(video.width, of: bounds.width), pane(interaction.width, of: bounds.width) else { return nil }
            return (video, interaction)
        }
    }

    private static func pane(_ length: CGFloat, of total: CGFloat) -> Bool {
        length.isFinite && length > 0 && length >= total * minimumPane
    }
}


enum DYLiveLayoutAVideo {

    static let statusMargin: CGFloat = 8

    static func aspect(of size: CGSize) -> CGFloat {
        guard size.width.isFinite, size.height.isFinite, size.width > 1, size.height > 1 else { return 0 }
        return size.width / size.height
    }



    static func frame(in pane: CGRect, aspect: CGFloat, safeTop: CGFloat) -> CGRect {
        let pane = pane.standardized
        guard pane.width > 1, pane.height > 1, pane.minX.isFinite, pane.minY.isFinite else { return .zero }
        let reportedTop = safeTop.isFinite && safeTop > 0.5 ? safeTop : 0
        let ceiling = reportedTop > 0 ? reportedTop + statusMargin : pane.minY
        let top = min(pane.maxY - 1, max(pane.minY, ceiling))
        let usable = CGRect(x: pane.minX, y: top, width: pane.width, height: pane.maxY - top)
        guard aspect.isFinite, aspect > 0 else { return usable }
        let fullWidthHeight = usable.width / aspect
        if fullWidthHeight <= usable.height {
            return CGRect(x: usable.minX, y: usable.maxY - fullWidthHeight, width: usable.width, height: fullWidthHeight)
        }
        let width = usable.height * aspect
        return CGRect(x: usable.midX - width / 2, y: usable.minY, width: width, height: usable.height)
    }
}
