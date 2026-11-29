



import SwiftUI
import WebKit

struct DYUploadScreen: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var page = DYUploadPage()

    var body: some View {
        NavigationStack {
            ZStack {
                DYUploadWebHost(page: page)
                    .ignoresSafeArea(edges: .bottom)
                if page.loading {
                    ProgressView().controlSize(.large)
                }
            }
            .background(Color.ddBackground.ignoresSafeArea())
            .navigationTitle("发布作品")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("douyin.upload.close")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu {
                        Button("发布视频", systemImage: "video") { page.open(.video) }
                        Button("发布图文", systemImage: "photo.on.rectangle") { page.open(.image) }
                        Button("作品管理", systemImage: "list.bullet.rectangle") { page.open(.manage) }
                        Divider()
                        Button("重新加载", systemImage: "arrow.clockwise") { page.web.reload() }
                    } label: {
                        Label("更多", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("douyin.upload.menu")
                }
            }
        }
        .onAppear { DYLiveModel.log("DDUPLOAD open") }
        .onDisappear { DYLiveModel.log("DDUPLOAD close lastPath=\(page.web.url?.path ?? "-")") }
    }
}

@MainActor
final class DYUploadPage: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    enum Target {
        case video, image, manage
        var url: URL {
            switch self {
            case .video: URL(string: "https://creator.douyin.com/creator-micro/content/upload")!
            case .image: URL(string: "https://creator.douyin.com/creator-micro/content/upload?default-tab=3")!
            case .manage: URL(string: "https://creator.douyin.com/creator-micro/content/manage")!
            }
        }
    }

    @Published var loading = true
    let web: WKWebView


    static let fitJS = #"""
    (() => {
      if (window.__ddUploadFit) return; window.__ddUploadFit = 1;
      const fit = () => {
        const vw = window.screen.width;
        const L = Math.round(Math.max(vw, 1040));
        const sc = (vw / L).toFixed(4);
        const want = `width=${L},initial-scale=${sc},minimum-scale=${sc},maximum-scale=3,user-scalable=yes,viewport-fit=cover`;
        let m = document.querySelector('meta[name=viewport]');
        if (!m) { if (!document.head) return; m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
        if (m.content !== want) { m.content = want; setTimeout(() => window.dispatchEvent(new Event('resize')), 60); }
      };
      fit();
      document.addEventListener('DOMContentLoaded', fit);
      new MutationObserver(fit).observe(document.documentElement, { childList: true, subtree: false });
      window.addEventListener('orientationchange', () => setTimeout(fit, 200));
    })();
    """#

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.allowsInlineMediaPlayback = true
        cfg.userContentController.addUserScript(WKUserScript(source: Self.fitJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        DYTrustLogin.install(in: cfg)
        DYLogoutBlock.install(in: cfg)
        DYWebErrorProbe.install(in: cfg, tag: "upload")
        web = WKWebView(frame: .zero, configuration: cfg)
        web.customUserAgent = DouyinWeb.userAgent
        web.allowsBackForwardNavigationGestures = true
        #if DEBUG
        web.isInspectable = true
        #endif
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.load(URLRequest(url: Target.video.url))
    }

    func open(_ t: Target) {
        loading = true
        web.load(URLRequest(url: t.url))
    }



    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { decisionHandler(.cancel); return }

        guard ["http", "https", "about", "blob", "data"].contains(scheme) else {
            DYLiveModel.log("DDUPLOAD block scheme=\(scheme)")
            decisionHandler(.cancel); return
        }

        if Self.isDouyinHost(url.host), let noAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) {
            decisionHandler(noAppLink); return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false

        DYLiveModel.log("DDUPLOAD page path=\(webView.url?.host ?? "-")\(webView.url?.path ?? "")")
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loading = false
        DYWebErrorProbe.nativeFailure("upload.navigation", web: webView, error: error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        loading = false
        DYWebErrorProbe.nativeFailure("upload.provisional", web: webView, error: error)
    }




    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }


    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        guard let top = Self.topController() else { completionHandler(); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        top.present(a, animated: true)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        guard let top = Self.topController() else { completionHandler(false); return }
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) })
        a.addAction(UIAlertAction(title: "确定", style: .default) { _ in completionHandler(true) })
        top.present(a, animated: true)
    }

    private static func isDouyinHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return ["douyin.com", "douyinpic.com", "douyinvod.com", "iesdouyin.com", "amemv.com", "snssdk.com", "bytedance.com", "zijieapi.com"]
            .contains { h == $0 || h.hasSuffix("." + $0) }
    }

    private static func topController() -> UIViewController? {
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
        var top = root
        while let p = top?.presentedViewController { top = p }
        return top
    }
}

private struct DYUploadWebHost: UIViewRepresentable {
    let page: DYUploadPage
    func makeUIView(context: Context) -> WKWebView { page.web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
