import Foundation
import SwiftUI
import WebKit












enum DYLogoutBlock {
    static let identifier = "dd-block-web-logout-v1"

    static let rules = #"[{"trigger":{"url-filter":"douyin\\.com/passport/web/logout"},"action":{"type":"block"}}]"#

    @MainActor private static var list: WKContentRuleList?
    @MainActor private static var waiting: [WeakController] = []
    private final class WeakController { weak var value: WKUserContentController?; init(_ v: WKUserContentController) { value = v } }


    @MainActor static func prepare() {
        guard list == nil else { return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: rules) { compiled, error in
            Task { @MainActor in
                guard let compiled else {
                    DYLiveModel.log("DDSESSION logout-block compile failed \(error?.localizedDescription ?? "-")")
                    return
                }
                list = compiled
                let pending = waiting.compactMap(\.value)
                waiting = []
                pending.forEach { $0.add(compiled) }
                DYLiveModel.log("DDSESSION logout-block ready late=\(pending.count)")
            }
        }
    }


    @MainActor static func install(in cfg: WKWebViewConfiguration) {
        if let list { cfg.userContentController.add(list); return }
        waiting.append(WeakController(cfg.userContentController))
        prepare()
    }
}

@MainActor
final class DYSessionWatch: NSObject, WKHTTPCookieStoreObserver {
    static let shared = DYSessionWatch()
    private var last: String??
    private var started = false

    var suppressed = 0
    var loginScreenOpen = false

    func start() {
        guard !started else { return }
        started = true
        WKWebsiteDataStore.default().httpCookieStore.add(self)
        Task { last = .some(await DYLoginState.sessionValue()) }
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in await self.check() }
    }

    private func check() async {
        let now = await DYLoginState.sessionValue()
        defer { last = .some(now) }
        guard case .some(let before) = last else { return }
        if Self.isLoss(before: before, now: now, suppressed: suppressed > 0 || loginScreenOpen) {
            DYLiveModel.log("DDSESSION lost sessionid (not by app) → prompt relogin")
            NotificationCenter.default.post(name: .dySessionLost, object: nil)
        } else if (before == nil) != (now == nil) {
            DYLiveModel.log("DDSESSION sessionid \(now == nil ? "gone" : "present") suppressed=\(suppressed > 0 || loginScreenOpen)")
        }
    }


    nonisolated static func isLoss(before: String?, now: String?, suppressed: Bool) -> Bool {
        before != nil && now == nil && !suppressed
    }
}

extension Notification.Name {

    static let dySessionLost = Notification.Name("retik.sessionLost")
}


struct DYSessionLostAlert: ViewModifier {
    var onRelogin: () -> Void
    @State private var show = false

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .dySessionLost)) { _ in show = true }
            .alert("抖音登录已失效", isPresented: $show) {
                Button("重新登录") { onRelogin() }
                Button("稍后", role: .cancel) {}
            } message: {
                Text("本机的抖音登录被清掉了，评论、私信、关注要重新登录后才能用。未发出的评论草稿还在。")
            }
    }
}
