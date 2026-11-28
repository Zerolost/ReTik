import SwiftUI
import UIKit


extension DYShareLink {


    static func shareText(for item: DYAweme) -> String {
        let title = item.desc.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        let head = title.isEmpty ? "" : (title.count > 60 ? String(title.prefix(60)) + "…" : title) + " "
        return "\(head)\(item.webURL.absoluteString) 复制此链接，打开抖音搜索，直接观看视频！"
    }


    static func resolve(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let final = response.url else { return nil }
        return videoID(in: final)
    }
}



@MainActor
final class DYClipboardLinkWatcher: ObservableObject {
    static let shared = DYClipboardLinkWatcher()

    @Published var pendingVideoID: String?
    private var lastChangeCount = -1
    private var handledText: String?

    func check() {
        #if DEBUG

        if let text = ProcessInfo.processInfo.environment["RETIK_SHARE_TEXT"], handledText == nil { handle(text); return }
        #endif

        guard UIApplication.shared.applicationState == .active else { return }
        let board = UIPasteboard.general
        guard board.changeCount != lastChangeCount else { return }
        lastChangeCount = board.changeCount
        guard board.hasStrings || board.hasURLs else { return }

        board.detectPatterns(for: [\.probableWebURL]) { result in
            guard case .success(let found) = result, found.contains(\.probableWebURL) else { return }
            Task { @MainActor in

                try? await Task.sleep(for: .milliseconds(600))
                guard UIApplication.shared.applicationState == .active else { return }
                let text = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString
                DYLiveModel.log("DDSHARELINK read ok=\(text != nil)")
                if let text { self.handle(text) }
            }
        }
    }

    private func handle(_ text: String) {
        guard text != handledText, let target = DYShareLink.target(in: text) else { return }
        handledText = text
        switch target {
        case .video(let id):
            DYLiveModel.log("DDSHARELINK open id=\(id)")
            pendingVideoID = id
        case .short(let url):
            Task {
                guard let id = await DYShareLink.resolve(url) else {
                    DYLiveModel.log("DDSHARELINK short unresolved"); return
                }
                DYLiveModel.log("DDSHARELINK open id=\(id) (short)")
                pendingVideoID = id
            }
        }
    }
}


enum DYCopyVideoLink {
    @MainActor static func copy(_ item: DYAweme) {
        UIPasteboard.general.string = DYShareLink.shareText(for: item)
    }
}



struct DYSharedLinkOpener: ViewModifier {
    let bridge: DouyinBridge
    @ObservedObject private var watcher = DYClipboardLinkWatcher.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appTheme) private var theme

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in if phase == .active { watcher.check() } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in watcher.check() }
            .onChange(of: watcher.pendingVideoID) { _, id in
                guard let id else { return }
                watcher.pendingVideoID = nil
                Task { await open(id) }
            }
    }

    private func open(_ id: String) async {
        do {
            let item = try await bridge.awemeDetail(id)
            let title = item.desc.isEmpty ? "分享的视频" : item.desc
            let playback = DYListTarget(title: title, items: [item], start: 0, model: nil).playback
            present { _ in
                DYListPlayer(bridge: bridge, title: title, playback: playback,
                             onAuthor: { _ in }, presentsAuthor: true)
            }
            DYLiveModel.log("DDSHARELINK presented id=\(id)")
        } catch {
            DYLiveModel.log("DDSHARELINK detail err \(error.localizedDescription)")
            presentAlert(error.localizedDescription)
        }
    }

    private func topController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private func present<V: View>(_ make: (@escaping () -> Void) -> V) {
        guard let top = topController() else { return }
        weak var host: UIViewController?

        let view = make { host?.dismiss(animated: true) }
            .environment(\.appTheme, theme)
            .modifier(DYHingeStateRoot())
        let controller = UIHostingController(rootView: AnyView(view))
        controller.modalPresentationStyle = .fullScreen
        host = controller
        top.present(controller, animated: true)
    }

    private func presentAlert(_ message: String) {
        guard let top = topController() else { return }
        let alert = UIAlertController(title: "打不开这条链接", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .cancel))
        top.present(alert, animated: true)
    }
}
