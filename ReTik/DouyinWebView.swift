





import SwiftUI
import WebKit

enum DouyinWeb {

    @MainActor static weak var chatWeb: WKWebView?
    static let home = URL(string: "https://www.douyin.com/?recommend=1")!
    static let zoomKey = "douyin_web_zoom_v1"
    static let zoomSteps: [Double] = [0.8, 0.9, 1.0, 1.1, 1.25]

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"


    static let goRecommendJS = "(()=>{const a=[...document.querySelectorAll('a')].find(a=>a.innerText.trim()==='推荐');if(a){a.click();return true}location.href='https://www.douyin.com/?recommend=1';return false})()"

    static let bootstrapJS = #"""
    (() => {
      const install = () => {
        if (window.__wuweiDouyin) return true;
        const root = document.documentElement;
        if (!root) return false;
        window.__wuweiDouyin = true;

        window.__wuweiFixViewport = () => {
          const vw = window.__wuweiViewW || window.screen.width;
          const uz = window.__wuweiZoom || 1;
          const L = Math.round(Math.max(vw / uz, window.__wuweiMinWidth || 760));
          const sc = (vw / L).toFixed(4);
          const want = `width=${L},initial-scale=${sc},minimum-scale=${sc},maximum-scale=${sc},user-scalable=no,viewport-fit=cover`;
          let m = document.querySelector('meta[name=viewport]');
          if (!m) { if (!document.head) return; m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
          if (m.content !== want) {
            m.content = want;
            clearTimeout(window.__wuweiRz);
            window.__wuweiRz = setTimeout(() => window.dispatchEvent(new Event('resize')), 60);
          }
        };
        const fixViewport = window.__wuweiFixViewport;
        fixViewport();
        new MutationObserver(fixViewport).observe(root, { childList: true, subtree: true });

        let sx = 0, sy = 0, st = 0, armed = false;
        const inFeed = t => {
          if (!t || !t.closest) return false;
          if (t.closest('[data-e2e="comment-list"], [class*="comment"], input, textarea')) return false;
          return !!t.closest('[data-e2e="feed-active-video"], [data-e2e="slideList"]');
        };
        const key = k => {
          const o = { key: k, code: k, keyCode: k === 'ArrowDown' ? 40 : 38, which: k === 'ArrowDown' ? 40 : 38, bubbles: true };
          document.dispatchEvent(new KeyboardEvent('keydown', o));
          document.dispatchEvent(new KeyboardEvent('keyup', o));
        };
        window.__wuweiKey = key;
        document.addEventListener('touchstart', e => {
          if (e.touches.length !== 1) { armed = false; return; }
          armed = inFeed(e.target);
          sx = e.touches[0].clientX; sy = e.touches[0].clientY; st = Date.now();
        }, { passive: true, capture: true });
        document.addEventListener('touchmove', e => {
          if (!armed) return;
          const dx = e.touches[0].clientX - sx, dy = e.touches[0].clientY - sy;
          if (Math.abs(dy) > Math.abs(dx)) e.preventDefault();
        }, { passive: false, capture: true });
        document.addEventListener('touchend', e => {
          if (!armed) return; armed = false;
          const t = e.changedTouches[0]; const dx = t.clientX - sx, dy = t.clientY - sy;
          if (Math.abs(dy) < 50 || Math.abs(dy) < Math.abs(dx) * 1.3 || Date.now() - st > 900) return;
          key(dy < 0 ? 'ArrowDown' : 'ArrowUp');
        }, { passive: true, capture: true });
        return true;
      };
      if (!install()) document.addEventListener('DOMContentLoaded', install, { once: true });
    })();
    """#
}


struct DouyinWebScreen: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DouyinWeb.zoomKey) private var zoom = 1.0
    @StateObject private var model = DouyinWebModel()
    var start: URL = DouyinWeb.home
    @State private var drag: CGSize = .zero

    @AppStorage("douyin_web_handle_x_v2") private var handleX = 0.0
    @AppStorage("douyin_web_handle_y_v2") private var handleY = 0.0

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.ddBackground.ignoresSafeArea()
                DouyinWebContainer(model: model, zoom: zoom, start: start)
                    .ignoresSafeArea(edges: [.bottom, .horizontal])
                if model.progress < 1 {
                    ProgressView(value: model.progress)
                        .tint(theme.accent.color(for: scheme))
                        .frame(maxWidth: .infinity)
                }

                HStack(spacing: 8) {
                    Button { dismiss() } label: {
                        Label("返回", systemImage: "chevron.backward")
                            .font(.system(size: theme.typography.pointSize(.headline), weight: .semibold))
                            .foregroundStyle(theme.media.onMedia.color(for: scheme))
                            .padding(.horizontal, 14).frame(height: 40)
                            .background(Capsule().fill(theme.media.chromeFill.color(for: scheme)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("douyin.web.back")
                    handle
                }
                .themeShadow(.floatingPanel)
                .padding(.leading, 10)
                .padding(.top, 4)
            }
        }

        .onDisappear { DYMessageCache.shared.invalidateScope() }
    }

    private func point(in size: CGSize, extra: CGSize) -> CGPoint {
        let r: CGFloat = 22
        let x = handleX > 0 ? CGFloat(handleX) * size.width : r + 6
        let y = handleY > 0 ? CGFloat(handleY) * size.height : r + 2
        return CGPoint(x: min(max(x + extra.width, r), size.width - r),
                       y: min(max(y + extra.height, r), size.height - r))
    }


    private var handle: some View {
        Menu {
            Button("网页后退一页", systemImage: "arrow.uturn.backward") { model.web?.goBack() }
                .disabled(!model.canGoBack)
            Button("刷新", systemImage: "arrow.clockwise") { model.web?.reload() }
            Button("推荐（上下滑）", systemImage: "play.square.stack") { model.web?.evaluateJavaScript(DouyinWeb.goRecommendJS) }
            Picker("页面缩放", selection: $zoom) {
                ForEach(DouyinWeb.zoomSteps, id: \.self) { z in
                    Text("\(Int(z * 100))%").tag(z)
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: theme.typography.pointSize(.headline), weight: .semibold))
                .foregroundStyle(theme.media.onMedia.color(for: scheme))
                .frame(width: 40, height: 40)
                .background(Circle().fill(theme.media.chromeFill.color(for: scheme)))
        }
        .accessibilityLabel("抖音菜单")
    }
}

@MainActor
final class DouyinWebModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var windowSize: CGSize = .zero
    @Published var canGoBack = false
    @Published var progress: Double = 0
    weak var web: WKWebView?

    var onAppMessage: ((String) -> Void)?


    var onUserLink: ((String) -> Void)?
    private var clickedLogin = false
    private var filledPhone = false
    private var filledCode = false
    private var observers: [NSKeyValueObservation] = []

    func attach(_ wv: WKWebView) {
        web = wv
        observers = [
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] w, _ in
                let p = w.estimatedProgress
                Task { @MainActor in self?.progress = p }
            },
            wv.observe(\.canGoBack, options: [.new]) { [weak self] w, _ in
                let b = w.canGoBack
                Task { @MainActor in self?.canGoBack = b }
            },
        ]
    }

    private static func isDouyinHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased() else { return false }
        return ["douyin.com", "douyinpic.com", "douyinvod.com", "iesdouyin.com", "amemv.com", "snssdk.com", "bytedance.com", "zijieapi.com"]
            .contains { h == $0 || h.hasSuffix("." + $0) }
    }


    static func userSecUid(from url: URL) -> String? {
        guard isDouyinHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 2, parts[0] == "user" else { return nil }
        let sec = String(parts[1])
        guard sec != "self", sec.count >= 20 else { return nil }
        return sec
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel); return
        }
        if let onUserLink, action.targetFrame?.isMainFrame != false, let sec = Self.userSecUid(from: url) {
            decisionHandler(.cancel)
            DYLiveModel.log("DDMSGUSER intercept nav sec=\(sec.prefix(12))")
            onUserLink(sec)
            return
        }

        guard ["http", "https", "about", "blob", "data"].contains(scheme) else {
            decisionHandler(.cancel); return
        }

        if Self.isDouyinHost(url.host), let noAppLink = WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) {
            decisionHandler(noAppLink); return
        }
        decisionHandler(.allow)
    }


    private var jumpedToFeed = false
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard DYDMProbe.enabled, webView === DYMessageCache.shared.chatModel.web else { return }
        DYChatWebSession.shared.noteProvisionalNavigation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        DYWebErrorProbe.nativeFailure("web.navigation", web: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        DYWebErrorProbe.nativeFailure("web.provisional", web: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if DYDMProbe.enabled, webView === DYMessageCache.shared.chatModel.web {
            DYChatWebSession.shared.noteDidFinish()
        }
        #if DEBUG

        if ProcessInfo.processInfo.environment["RETIK_OPEN"] == "login", !clickedLogin {
            clickedLogin = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                webView.evaluateJavaScript("(()=>{const b=[...document.querySelectorAll('button,div,span,a')].find(e=>e.childElementCount===0&&e.innerText&&e.innerText.trim()==='登录');if(b){b.click();(b.closest('button')||b.parentElement).click();return 'clicked'}return 'none'})()")

                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    let js = """
                    (()=>{
                      const all=[...document.querySelectorAll('*')];
                      const qr=all.find(e=>e.childElementCount===0&&e.innerText&&/扫码/.test(e.innerText.trim())&&e.innerText.trim().length<10);
                      if(qr){qr.click();(qr.parentElement||qr).click();}
                      const ic=all.find(e=>/qrcode|scan|qr-/i.test((e.className&&e.className.baseVal!==undefined?e.className.baseVal:e.className)||''));
                      if(!qr&&ic){ic.click();}
                      const box=all.find(e=>/登录后免费畅享/.test(e.innerText||'')&&e.childElementCount>2&&e.innerText.length<400);
                      const imgs=[...document.querySelectorAll('img,canvas')].filter(i=>{const r=i.getBoundingClientRect();return r.width>100&&r.width<400&&Math.abs(r.width-r.height)<10}).map(i=>i.tagName+':'+Math.round(i.getBoundingClientRect().width)+':'+(i.src||'').slice(0,40));
                      return 'qr='+(qr?qr.innerText:'-')+' icon='+(ic?String(ic.className).slice(0,40):'-')+' squares='+imgs.join(',')+' box='+(box?box.innerText.replace(/\\s+/g,' ').slice(0,200):'-');
                    })()
                    """
                    webView.evaluateJavaScript(js) { r, _ in DYLiveModel.log("DDLOGIN " + String(describing: r ?? "nil")) }
                }
            }
        }

        if let phone = ProcessInfo.processInfo.environment["RETIK_LOGIN_PHONE"], !phone.isEmpty, !filledPhone {
            filledPhone = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                let js = """
                (()=>{
                  const setter=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;
                  const ins=[...document.querySelectorAll('input')].filter(i=>i.type==='tel'||/手机号|请输入手机/.test(i.placeholder||''));
                  if(!ins.length) return 'no-input';
                  setter.call(ins[0],'\(phone)');
                  ins[0].dispatchEvent(new Event('input',{bubbles:true}));
                  ins[0].dispatchEvent(new Event('change',{bubbles:true}));
                  ins[0].blur();
                  const btn=[...document.querySelectorAll('button,div,span,a')].find(e=>e.childElementCount===0&&e.innerText&&/获取验证码|发送验证码|获取短信/.test(e.innerText.trim()));
                  if(btn){(btn.closest('button')||btn.parentElement||btn).click();return 'filled+code-sent'}
                  return 'filled-no-btn:'+ins.length;
                })()
                """
                webView.evaluateJavaScript(js) { r, _ in DYLiveModel.log("DDLOGINFILL " + String(describing: r ?? "nil")) }
            }
        }

        if let code = ProcessInfo.processInfo.environment["RETIK_LOGIN_CODE"], !code.isEmpty, !filledCode {
            filledCode = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                let js = """
                (()=>{
                  const setter=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;
                  const ins=[...document.querySelectorAll('input')].filter(i=>i.type!=='tel'&&(/验证码|code/i.test(i.placeholder||'')||i.maxLength===6));
                  if(!ins.length) return 'no-code-input';
                  setter.call(ins[0],'\(code)');
                  ins[0].dispatchEvent(new Event('input',{bubbles:true}));
                  ins[0].dispatchEvent(new Event('change',{bubbles:true}));
                  const btn=[...document.querySelectorAll('button,div,span,a')].find(e=>e.childElementCount===0&&e.innerText&&/^登录$|立即登录/.test(e.innerText.trim().replace(/\\s/g,'')));
                  if(btn){(btn.closest('button')||btn.parentElement||btn).click();return 'code+login-clicked'}
                  return 'code-filled-no-btn';
                })()
                """
                webView.evaluateJavaScript(js) { r, _ in DYLiveModel.log("DDLOGINCODE " + String(describing: r ?? "nil")) }
            }
        }
        #endif
        guard !jumpedToFeed, webView.url?.path.hasPrefix("/jingxuan") == true else { return }
        jumpedToFeed = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { webView.evaluateJavaScript(DouyinWeb.goRecommendJS) }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        DDWebAppearance.synchronize(webView)
        (webView as? DouyinFitWebView)?.syncViewport()
    }



    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if let onUserLink, let sec = Self.userSecUid(from: url) {
                DYLiveModel.log("DDMSGUSER intercept open sec=\(sec.prefix(12))")
                onUserLink(sec)
                return nil
            }
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}


final class DDAppMessageHandler: NSObject, WKScriptMessageHandler {
    private let model: DouyinWebModel
    init(_ model: DouyinWebModel) { self.model = model }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? String else { return }
        if DYDMProbe.enabled, DYDMProbeBridge.consume(body, message: message) { return }
        model.onAppMessage?(body)
    }
}



private let ddUserLinkHookJS = #"""
(() => {
  if (window.__ddUserLinkHook) return; window.__ddUserLinkHook = 1;
  const post = (o) => { try { window.webkit.messageHandlers.ddMsg.postMessage(JSON.stringify(o)); } catch (e) {} };
  const userSec = (href) => {
    try {
      const u = new URL(href, location.href);
      if (!/(^|\.)douyin\.com$/.test(u.hostname)) return null;
      const m = u.pathname.match(/^\/user\/([^/?#]+)/);
      return m && m[1] !== 'self' && m[1].length >= 20 ? m[1] : null;
    } catch (e) { return null; }
  };
  const inChat = () => /\/chat/.test(location.pathname);
  document.addEventListener('click', ev => {
    try {
      if (!inChat()) return;
      const a = ev.target && ev.target.closest && ev.target.closest('a[href]');
      const sec = a && userSec(a.getAttribute('href'));
      if (!sec) return;
      ev.preventDefault(); ev.stopPropagation(); ev.stopImmediatePropagation();
      post({type: 'user', sec});
    } catch (e) {}
  }, true);
  for (const k of ['pushState', 'replaceState']) {
    const orig = history[k];
    history[k] = function(state, title, url) {
      try {
        const sec = url != null && inChat() ? userSec(String(url)) : null;
        if (sec) { post({type: 'user', sec}); return; }
      } catch (e) {}
      return orig.apply(this, arguments);
    };
  }
  const origOpen = window.open;
  window.open = function(url) {
    try {
      const sec = url != null && inChat() ? userSec(String(url)) : null;
      if (sec) { post({type: 'user', sec}); return null; }
    } catch (e) {}
    return origOpen.apply(this, arguments);
  };
})();
"""#




private let ddVideoTapHookJS = #"""
(() => {
  if (window.__ddVideoTapHook) return; window.__ddVideoTapHook = 1;
  const post = (o) => { try { window.webkit.messageHandlers.ddMsg.postMessage(JSON.stringify(o)); } catch (e) {} };
    const payloadOf = root => {
      const seen2 = new Set();
      for (let n = root, d = 0; n && d < 12; n = n.parentElement, d++) {
        for (const k of Object.keys(n)) {
          if (k.startsWith('__reactProps')) {
            const m = n[k]?.message;
            if (m) { try { return m.parsedContent || JSON.parse(m.content || 'null'); } catch (_) { return null; } }
          }
          if (!k.startsWith('__reactFiber') && !k.startsWith('__reactInternalInstance')) continue;
          for (let f = n[k], depth = 0; f && depth < 24 && !seen2.has(f); f = f.return, depth++) {
            seen2.add(f);
            const m = f.memoizedProps?.message;
            if (m) { try { return m.parsedContent || JSON.parse(m.content || 'null'); } catch (_) { return null; } }
          }
        }
        if (n.matches?.('[data-e2e="message-item"]')) break;
      }
      return null;
    };
  const findID = (root) => {


    const fromMessage = message => {
      try {
        const payload = message.parsedContent || JSON.parse(message.content || 'null');



        const pick = v => (typeof v === 'number' && Number.isSafeInteger(v)) ? null : (typeof v === 'string' ? v : null);
        const id = pick(payload?.itemId) || pick(payload?.item_id)
          || pick(payload?.aweme_info?.aweme_id) || pick(payload?.aweme_info?.item_id);
        if (typeof id !== 'string' || !/^\d{15,25}$/.test(id)) return null;

        if ([11054, 11055].includes(Number(payload?.aweType)) && (payload?.item_id || payload?.aweme_info)) return id;


        const awe = Number(payload?.aweType);
        const isWork = awe === 800
          || Number(payload?.image_count) > 0
          || payload?.is_slides === true
          || Number(payload?.awemeType) === 68;
        return isWork ? id : null;
      } catch (_) { return null; }
    };
    const seen = new Set();
    for (let n = root, d = 0; n && d < 12; n = n.parentElement, d++) {
      for (const k of Object.keys(n)) {
        if (k.startsWith('__reactProps')) {
          const message = n[k]?.message;
          if (message) return fromMessage(message);
        }
        if (!k.startsWith('__reactFiber') && !k.startsWith('__reactInternalInstance')) continue;
        for (let f = n[k], depth = 0; f && depth < 24 && !seen.has(f); f = f.return, depth++) {
          seen.add(f);
          const message = f.memoizedProps?.message;

          if (message) return fromMessage(message);
        }
      }
      if (n.matches?.('[data-e2e="message-item"]')) break;
    }
    return null;
  };

    const idFromCard = card => {
      const attr = (el, names) => { for (const n of names) { const v = el.getAttribute?.(n); if (v && /^\d{15,25}$/.test(v)) return v; } return null; };
      const anchors = card.querySelectorAll ? [...card.querySelectorAll('[href],[data-aweme-id],[data-item-id],[data-id]')] : [];
      for (const a of anchors) {
        const href = a.getAttribute('href') || '';
        const m = /\/(?:note|video|share\/(?:note|video))\/(\d{15,25})/.exec(href);
        if (m) return m[1];
        const direct = attr(a, ['data-aweme-id', 'data-item-id', 'data-id']);
        if (direct) return direct;
      }
      const self = attr(card, ['data-aweme-id', 'data-item-id', 'data-id']);
      return self || null;
    };
  document.addEventListener('click', (ev) => {
    try {
      if (!/\/chat/.test(location.pathname)) return;
      const t = ev.target;
      const pane = t.closest('[class*="componentsRightPanel"],[class*="rightPanel"]');
      if (!pane) return;

      if (String(t.className || '').includes('MessageItemImage') || String((t.parentElement && t.parentElement.className) || '').includes('MessageItemImage')) return;

      let media = t.closest('[class*="ShareAweme"],[class*="BulletBulletVideo"],[class*="videoCard"],[class*="VideoCard"],[class*="ShareImage"],[class*="BulletBulletImage"],[class*="imageCard"],[class*="ImageCard"]');

      if (!media) {
        media = t.closest('[data-e2e="message-item"], [class*="MessageItem"]');
        if (!media) return;
      }

      let card = null;
      for (let n = media.parentElement; n && n !== pane; n = n.parentElement) {
        if (String(n.className || '').includes('MessageItem')) { card = n; break; }
      }
      if (!card) card = media;
      const id = findID(card) || idFromCard(card);
      if (id) {
        ev.preventDefault(); ev.stopPropagation();
        console.log('DDVIDEOTAP jump ' + id);
        post({type: 'video', id: id});
        return;
      }

      let diag = {};
      try {
        diag.classes = String(media.className || '') + ' | ' + String(card.className || '');
        diag.images = card.querySelectorAll ? card.querySelectorAll('img').length : -1;
        diag.hrefs = card.querySelectorAll
          ? [...card.querySelectorAll('[href]')].slice(0, 3).map(e => String(e.getAttribute('href') || '').slice(0, 120))
          : [];
        const pl = payloadOf(card);
        diag.aweType = pl && pl.aweType != null ? String(pl.aweType) : null;
        diag.keys = pl ? Object.keys(pl).slice(0, 24).join(',') : null;
        diag.itemId = pl && /^\d{15,25}$/.test(String(pl.itemId || '')) ? String(pl.itemId) : null;
        diag.html = String(card.outerHTML || '').slice(0, 500);
        const chain = [];
        for (let n = card, d = 0; n && d < 6 && chain.length < 14; n = n.parentElement, d++) {
          for (const k of Object.keys(n).filter(k => k.startsWith('__react')).slice(0, 2)) {
            for (let f = n[k], i = 0; f && i < 6 && chain.length < 14; f = f.return, i++) {
              const p = f.memoizedProps;
              if (!p) continue;
              const names = Object.keys(p).slice(0, 8).join('/');
              if (names) chain.push(d + ':' + i + ':' + names);
              if (p.message) chain.push('MSG@' + d + ':' + i + ':' + Object.keys(p.message).slice(0, 10).join('/'));
            }
          }
        }
        diag.chain = chain.join(' ; ').slice(0, 800);
      } catch (e) { diag.err = String(e && e.message); }
      post(Object.assign({type: 'video-miss', html: 'shared-video-payload-unavailable'}, diag));
    } catch (e) {}
  }, true);
})();
"""#

struct DouyinWebContainer: UIViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: DouyinWebModel
    let zoom: Double
    let start: URL
    func makeUIView(context: Context) -> WKWebView {
        Self.instantiate(model: model, zoom: zoom, start: start, scheme: scheme)
    }

    static func instantiate(model: DouyinWebModel, zoom: Double, start: URL, includeProbe: Bool = false,
                            scheme: ColorScheme? = nil) -> WKWebView {
        let isChat = DDWebAppearance.isChatURL(start)
        let cfg = WKWebViewConfiguration()
        DDWebAppearance.install(in: cfg)
        cfg.websiteDataStore = .default()
        DYKeyStateProbe.install(in: cfg, tag: isChat ? "chat" : "web")
        DYWebErrorProbe.install(in: cfg, tag: isChat ? "chat" : "web")
        #if DEBUG
        if DYMessageFixture.enabled && isChat { cfg.websiteDataStore = .nonPersistent() }
        #endif
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        if start.host == "live.douyin.com" { cfg.mediaTypesRequiringUserActionForPlayback = .all }
        #if DEBUG


        if ProcessInfo.processInfo.environment["RETIK_APPEARANCE_WEB_LIVE"] == "1" {
            cfg.mediaTypesRequiringUserActionForPlayback = .all
        }
        #endif

        cfg.preferences.isElementFullscreenEnabled = true
        cfg.allowsPictureInPictureMediaPlayback = true
        cfg.defaultWebpagePreferences.preferredContentMode = .mobile
        cfg.userContentController.addUserScript(
            WKUserScript(source: DouyinWeb.bootstrapJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        cfg.userContentController.addUserScript(
            WKUserScript(source: DouyinWeb.bootstrapJS, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if includeProbe {

            cfg.userContentController.addUserScript(WKUserScript(source: """
            (() => { const L = window.__ddErrs = window.__ddErrs || []; const add = m => { if (L.length < 40) L.push(String(m).slice(0, 160)); };
              addEventListener('error', e => add((e.message || (e.target && (e.target.src || e.target.href)) || 'err') + ''), true);
              addEventListener('unhandledrejection', e => add('rej ' + (e.reason && (e.reason.message || e.reason)))); })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        DYTrustLogin.install(in: cfg)

        cfg.userContentController.addUserScript(
            WKUserScript(source: ddVideoTapHookJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        if isChat {

            DYLogoutBlock.install(in: cfg)
            cfg.setURLSchemeHandler(DYChatImageSchemeHandler(), forURLScheme: DYChatImageCache.scheme)
            cfg.userContentController.addUserScript(
                WKUserScript(source: DYChatImageRewrite.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))

            cfg.userContentController.addUserScript(
                WKUserScript(source: DYChatMessageMenu.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))

            cfg.userContentController.addUserScript(
                WKUserScript(source: DYChatImagePreviewClose.script, injectionTime: .atDocumentStart, forMainFrameOnly: true))

            DYIMProbe.install(in: cfg)
            DYIMSendCapture.install(in: cfg)

            cfg.userContentController.addUserScript(
                WKUserScript(source: ddUserLinkHookJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }

        cfg.userContentController.add(DDAppMessageHandler(model), name: "ddMsg")
        DYLiveModel.log("DDMSG ddmsg-handler registered")
        if includeProbe {
            cfg.userContentController.addUserScript(
                WKUserScript(source: DYDMProbeScript.install, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }


        cfg.userContentController.addUserScript(WKUserScript(source: """
        (() => {
          if (window.MediaSource || !window.ManagedMediaSource) return;
          window.MediaSource = window.ManagedMediaSource;
          window.SourceBuffer = window.SourceBuffer || window.ManagedSourceBuffer;
          const d = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
          if (d && d.set) Object.defineProperty(HTMLMediaElement.prototype, 'src', { configurable: true, get: d.get,
            set(v) { try { this.disableRemotePlayback = true } catch (e) {} d.set.call(this, v) } });
          const so = HTMLMediaElement.prototype.hasOwnProperty('srcObject') && Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'srcObject');
          if (so && so.set) Object.defineProperty(HTMLMediaElement.prototype, 'srcObject', { configurable: true, get: so.get,
            set(v) { try { this.disableRemotePlayback = true } catch (e) {} so.set.call(this, v) } });
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let wv = DouyinFitWebView(frame: .zero, configuration: cfg)
        wv.onWindowSizeChange = { [weak model] size in model?.windowSize = size }
        wv.customUserAgent = DouyinWeb.userAgent
        wv.navigationDelegate = model
        wv.uiDelegate = model
        wv.allowsBackForwardNavigationGestures = true
        if isChat { wv.scrollView.keyboardDismissMode = .interactive }
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.userZoom = zoom
        #if DEBUG
        wv.isInspectable = true
        #endif
        let stored = UserDefaults.standard.string(forKey: DDAppearance.key) ?? DDAppearance.dark.rawValue
        let initialScheme = scheme ?? DDAppearance(rawValue: stored)?.colorScheme
            ?? (wv.traitCollection.userInterfaceStyle == .dark ? .dark : .light)
        DDWebAppearance.apply(to: wv, scheme: initialScheme, chat: isChat)
        model.attach(wv)
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_APPEARANCE_WEB_FIXTURE"] == "1" {
            wv.loadHTMLString(DDAppearanceWebProbe.html, baseURL: start)
            return wv
        }
        if DYMessageFixture.enabled && isChat {
            wv.loadHTMLString(DYMessageFixture.page, baseURL: URL(string: "https://www.douyin.com/chat"))
            return wv
        }
        #endif
        if isChat { DouyinWeb.chatWeb = wv }
        wv.load(URLRequest(url: start))
        return wv
    }

    func updateUIView(_ wv: WKWebView, context: Context) {
        DDWebAppearance.apply(to: wv, scheme: scheme, chat: DDWebAppearance.isChatURL(wv.url ?? start))
        (wv as? DouyinFitWebView)?.userZoom = zoom
    }
}


final class DouyinFitWebView: WKWebView {
    var onWindowSizeChange: ((CGSize) -> Void)?
    private var lastWindowSize: CGSize = .zero
    var userZoom: Double = 1 { didSet { if oldValue != userZoom { syncViewport() } } }
    private var lastWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        if let size = window?.bounds.size, size != lastWindowSize {
            lastWindowSize = size
            DispatchQueue.main.async { [weak self] in self?.onWindowSizeChange?(size) }
        }
        if abs(bounds.width - lastWidth) > 0.5 { lastWidth = bounds.width; syncViewport() }
    }

    func syncViewport() {
        guard bounds.width > 0 else { return }
        evaluateJavaScript("window.__wuweiViewW = \(Int(bounds.width)); window.__wuweiZoom = \(userZoom); window.__wuweiFixViewport && window.__wuweiFixViewport();")
    }
}
