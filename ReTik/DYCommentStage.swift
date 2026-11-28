import SwiftUI











struct DYCommentStage<Feed: View, Author: View>: View {
    let geo: GeometryProxy
    let bridge: DouyinBridge

    let aweme: DYAweme?
    @Binding var showComments: Bool
    let showSearch: Bool
    let isLive: Bool

    let stacksLandscapeComments: Bool

    let hidesCommentStatus: Bool
    let horizontalCommentStatus: Bool

    var showsCaption = false

    var authorPane: (id: String?, workOpen: Bool, supportsSidePanel: Bool)? = nil

    var onPage: ((Int) -> Void)? = nil

    var onLiveTap: (() -> Void)? = nil
    @ViewBuilder var feed: () -> Feed
    @ViewBuilder var author: () -> Author

    var onLayout: (_ resident: Bool, _ bookFold: Bool) -> Void = { _, _ in }

    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    @State private var padShown = false
    @State private var padTimer: Task<Void, Never>?
    @State private var keyboardUp = false

    @State private var lastTouch = Date.distantPast
    static var padDelay: Double { 4 }

    var body: some View {
        let authorOpen = authorPane?.id != nil
        let showsAuthorPane = (authorPane?.supportsSidePanel ?? false) && authorOpen
        let placement = showComments && !showSearch && !authorOpen && !isLive
            ? DYInlineCommentPlacement(geo, aweme: aweme, enabled: stacksLandscapeComments,
                                       showsCaption: showsCaption, usesCompactPanel: stacksLandscapeComments)
            : nil
        let layout = DYCommentPaneMetrics(geo, isPresented: !showSearch && (showsAuthorPane || (showComments && placement == nil)),
                                          allowsResident: !showSearch && !isLive,
                                          paneFraction: showsAuthorPane ? 0.5 : nil,
                                          keepsSideBySide: showsAuthorPane && (authorPane?.workOpen ?? false))
        let w = geo.size.width, h = geo.size.height

        let padLayout = layout.resident && layout.showsPane && !layout.sideBySide && !showsAuthorPane && !authorOpen

        let liveHere = aweme == nil && onLiveTap != nil
        let padActive = padLayout && ((padShown && aweme != nil) || liveHere)

        return ZStack(alignment: .topLeading) {
            feed()
                .environment(\.dyTouchpadEngaged, padActive)
                .frame(width: layout.videoSize.width, height: layout.videoSize.height, alignment: .topLeading)
                .environment(\.dyRestrictsPlaybackToPane, layout.showsPane && layout.sideBySide)

                .modifier(DDClipIf(on: layout.showsPane && layout.sideBySide))
            if layout.showsPane {
                Group {
                    if showsAuthorPane {
                        author()
                            .padding(.trailing, layout.trailingInset)
                    } else if let cur = aweme {
                        DYCommentPanel(bridge: bridge, aweme: cur,
                                       onClose: layout.resident && !showsCaption ? nil : { showComments = false },
                                       fillsPane: true,
                                       trailingInset: horizontalCommentStatus ? geo.safeAreaInsets.trailing : layout.trailingInset,
                                       horizontalStatus: horizontalCommentStatus)
                            .id(cur.id)
                            .opacity(padActive ? 0 : 1)
                            .allowsHitTesting(!padActive)
                            .background(DYTouchSniffer { lastTouch = Date() })
                    } else {

                        Color.black
                    }
                }
                .padding(.top, !DYDuoMetrics.isDuoHardware && layout.sideBySide ? DYDuoMetrics.windowSafeTop : 0)
                .frame(width: layout.paneSize.width, height: layout.paneSize.height)
                .clipped()

                .overlay {
                    if padActive {
                        DYTouchpadPane(onTap: {
                            if liveHere { DYLiveModel.log("DDTOUCHPAD tap → 进直播间"); onLiveTap?(); return }
                            withAnimation(.easeInOut(duration: 0.25)) { padShown = false }
                            lastTouch = Date()
                            armPad()
                        }, onPage: onPage, hint: liveHere ? "轻点进入直播间" : nil)
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.35), value: padActive)
                .dyDeskLight(layout.resident && !layout.sideBySide && !authorOpen, videoHeight: layout.videoSize.height)
                .overlay(alignment: .leading) {
                    if layout.sideBySide { Color(uiColor: .separator).frame(width: 0.5) }
                }
                .padding(.leading, layout.paneOrigin.x)
                .padding(.top, layout.paneOrigin.y)
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .overlayPreferenceValue(DYTouchpadActionsKey.self, alignment: .topLeading) { actions in
            if padActive, aweme != nil, let actions {
                actions.view
                    .fixedSize()
                    .padding(.trailing, 12 + layout.trailingInset)
                    .frame(width: layout.paneSize.width, height: layout.paneSize.height, alignment: .trailing)
                    .padding(.leading, layout.paneOrigin.x)
                    .padding(.top, layout.paneOrigin.y)
                    .transition(.opacity)
                    .accessibilityIdentifier("douyin.touchpad.rail")
            }
        }
        .onChange(of: layout.resident, initial: true) { _, resident in
            onLayout(resident, layout.resident && layout.sideBySide)
        }
        .onChange(of: layout.resident && layout.sideBySide, initial: true) { _, bookFold in
            onLayout(layout.resident, bookFold)
        }

        .onChange(of: padLayout, initial: true) { _, on in
            DYLiveModel.log("DDTOUCHPAD layout=\(on ? "半折叠上下分" : "其他")")
            padTimer?.cancel()
            padShown = on
        }

        .onChange(of: liveHere) { _, live in
            if live, padLayout { padTimer?.cancel(); padShown = true }
        }

        .onChange(of: showComments) { _, _ in
            if padShown, padLayout { withAnimation(.easeInOut(duration: 0.25)) { padShown = false }; lastTouch = Date(); armPad() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardUp = false
            lastTouch = Date()
        }
        .background((layout.resident ? Color.black : theme.media.strongScrim.color(for: scheme)).ignoresSafeArea())
        .animation(showSearch ? nil : .snappy, value: layout.resident)
        .animation(!showSearch && layout.sideBySide ? .snappy : nil, value: showComments)
        .animation(showSearch ? nil : .snappy, value: authorPane?.id)
        .modifier(DYInlineCommentOverlay(placement: placement, bridge: bridge, aweme: aweme,
                                         onClose: { showComments = false }))
        .dyBottomSheet(isPresented: Binding(
            get: { !showSearch && showComments && placement == nil && !layout.sideBySide && !layout.resident },
            set: { if placement == nil && !(authorPane?.supportsSidePanel ?? false) && !layout.resident { showComments = $0 } }
        ), kind: .comments, hidesStatusBar: hidesCommentStatus) {
            if let cur = aweme {
                DYCommentSheet(bridge: bridge, aweme: cur, onClose: { showComments = false })
            }
        }
    }
}

extension DYCommentStage {

    fileprivate func armPad() {
        padTimer?.cancel()
        let armed = Date()
        padTimer = Task { @MainActor in
            var lastReason = ""
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                let idle = Date().timeIntervalSince(max(armed, lastTouch))
                let reason = keyboardUp ? "键盘弹着" : DYTouchpadHold.shared.composing ? "正在回复" : idle < Self.padDelay ? "" : "ok"
                if reason == "ok" {
                    withAnimation(.easeInOut(duration: 0.35)) { padShown = true }
                    DYLiveModel.log("DDTOUCHPAD on（评论 \(Int(Self.padDelay)) 秒没动）")
                    return
                }
                if !reason.isEmpty, reason != lastReason { DYLiveModel.log("DDTOUCHPAD 先不切：\(reason)") }
                lastReason = reason
            }
        }
    }
}

extension DYCommentStage where Author == EmptyView {
    init(geo: GeometryProxy, bridge: DouyinBridge, aweme: DYAweme?, showComments: Binding<Bool>,
         showSearch: Bool, isLive: Bool, stacksLandscapeComments: Bool,
         hidesCommentStatus: Bool, horizontalCommentStatus: Bool,
         onPage: ((Int) -> Void)? = nil,
         onLiveTap: (() -> Void)? = nil,
         @ViewBuilder feed: @escaping () -> Feed,
         onLayout: @escaping (_ resident: Bool, _ bookFold: Bool) -> Void = { _, _ in }) {
        self.init(geo: geo, bridge: bridge, aweme: aweme, showComments: showComments, showSearch: showSearch,
                  isLive: isLive, stacksLandscapeComments: stacksLandscapeComments,
                  hidesCommentStatus: hidesCommentStatus, horizontalCommentStatus: horizontalCommentStatus,
                  onPage: onPage, onLiveTap: onLiveTap, feed: feed, author: { EmptyView() }, onLayout: onLayout)
    }
}

extension EnvironmentValues {

    @Entry var dyCommentsOpen = false

    @Entry var dyRestrictsPlaybackToPane = false
}







struct DDClipIf: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content.clipShape(DDPaneClipShape(on: on))
    }
}



private struct DDPaneClipShape: Shape {
    let on: Bool
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: on ? 0 : -200, dy: -200))
    }
}
