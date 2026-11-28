import Foundation
import WebKit










enum DYTrustLogin {
    static let script = #"""
    (() => {
      if (window.__ddTrustAuto) return;
      window.__ddTrustAuto = true;
      window.__ddTrustClicked = 0;
      const pick = () => document.querySelector('.trust-login-dialog-button-confirm')
        || [...document.querySelectorAll('[class*="trust-login-menu"] button, [class*="trust-login-menu"] [class*="confirm"]')]
             .find(e => (e.innerText || '').trim() === '保存');
      const tryClick = () => {
        const b = pick();
        if (!b || b.__ddClicked) return;
        b.__ddClicked = true;
        b.click();
        window.__ddTrustClicked += 1;
      };
      const start = () => {
        tryClick();
        new MutationObserver(tryClick).observe(document.documentElement, { childList: true, subtree: true });
      };
      if (document.documentElement) start(); else document.addEventListener('DOMContentLoaded', start);
    })();
    """#

    static func install(in cfg: WKWebViewConfiguration) {
        cfg.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }


    @MainActor
    static func waitClicked(in web: WKWebView, seconds: Double) async -> Int {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let n = (try? await web.evaluateJavaScript("window.__ddTrustClicked || 0")) as? Int ?? 0
            if n > 0 {

                try? await Task.sleep(for: .milliseconds(1200))
                return n
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return 0
    }
}
