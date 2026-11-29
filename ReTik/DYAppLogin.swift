import SwiftUI
import WebKit









struct DYAppLoginScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @StateObject private var page = DYLoginPage()
    @State private var phone = ""
    @State private var code = ""
    @StateObject private var nativeLogin = DYNativeLogin.shared
    @State private var mfaCode = ""

    @State private var mode: Mode = .code
    #if DEBUG
    static var autoCapture: Bool { ProcessInfo.processInfo.environment["RETIK_LOGIN_AUTOCAP"] == "1" }
    #else
    static let autoCapture = false
    #endif
    @FocusState private var focus: Field?

    enum Mode { case code, native }
    static let nativeAvailable = true
    enum Field { case phone, code }

    var body: some View {
        NavigationStack {
            ZStack {

                DYLoginWebHost(page: page)
                    .opacity(page.needsWeb ? 1 : 0.011)
                    .allowsHitTesting(page.needsWeb)
                    .accessibilityHidden(!page.needsWeb)
                if !page.needsWeb {
                    form
                        .background(Color.ddBackground)
                }
            }
            .navigationTitle(page.needsWeb ? "抖音安全验证" : "登录抖音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }.accessibilityIdentifier("douyin.login.close")
                }
                if page.needsWeb {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("回到登录") { page.needsWeb = false }
                    }
                }
            }
        }
        .onChange(of: page.loggedIn) { _, ok in if ok { dismiss() } }
        .onChange(of: nativeLogin.phase) { _, ph in if ph == .done { dismiss() } }
        .onChange(of: page.askScan) { _, ask in if ask { mode = .native } }

        .onAppear {
            DYSessionWatch.shared.loginScreenOpen = true

            nativeLogin.reset()
            #if DEBUG

            if Self.autoCapture, ProcessInfo.processInfo.environment["RETIK_LOGIN_DRYRUN"] == "1" {
                let fake = "13800138000"
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { page.sendCode(phone: fake) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) { page.login(phone: fake, code: "123456") }
            }
            #endif
        }
        .onDisappear { DYSessionWatch.shared.loginScreenOpen = false }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Picker("登录方式", selection: $mode) {
                    Text("验证码登录").tag(Mode.code)
                    Text("扫码登录").tag(Mode.native)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("douyin.login.mode")

                if mode == .native { nativeForm } else { codeForm }

                if page.savingTrust {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("登录成功，正在保存登录信息…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .accessibilityIdentifier("douyin.login.savingTrust")
                }
                if let msg = page.message {
                    Text(msg).font(.footnote).foregroundStyle(theme.status.danger.color(for: scheme))
                        .accessibilityIdentifier("douyin.login.message")
                }
                Text("App 直接向抖音登录，验证码和扫码结果只发给抖音。登录即代表同意抖音《用户协议》和《隐私政策》。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: mode) { _, m in


            if m == .code { nativeLogin.cancel() }
        }
    }

    private var codeForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("+86").foregroundStyle(.secondary)
                TextField("手机号", text: $phone)
                    .keyboardType(.numberPad).textContentType(.telephoneNumber)
                    .focused($focus, equals: .phone)
                    .accessibilityIdentifier("douyin.login.phone")
            }
            .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: WuWeiDesign.Spacing.md))

            HStack(spacing: 10) {
                TextField("验证码", text: $code)
                    .keyboardType(.numberPad).textContentType(.oneTimeCode)
                    .focused($focus, equals: .code)
                    .accessibilityIdentifier("douyin.login.code")
                Button(smsCountdown > 0 ? "\(smsCountdown)s 后重发" : "获取验证码") {
                    focus = .code
                    if Self.nativeAvailable { Task { await nativeLogin.sendSmsCode(phone: digits(phone)) } }
                    else { page.sendCode(phone: digits(phone)) }
                }
                .disabled(digits(phone).count != 11 || smsCountdown > 0 || smsBusy)
                .accessibilityIdentifier("douyin.login.sendcode")
            }
            .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: WuWeiDesign.Spacing.md))

            if Self.nativeAvailable {
                if !nativeLogin.smsHint.isEmpty, nativeLogin.smsError.isEmpty {
                    Text(nativeLogin.smsHint).font(.footnote).foregroundStyle(.secondary)
                }
                if !nativeLogin.smsError.isEmpty {
                    Text(nativeLogin.smsError).font(.footnote).foregroundStyle(theme.status.danger.color(for: scheme))
                        .accessibilityIdentifier("douyin.login.native.sms.error")
                }
            }

            Button {
                focus = nil
                if Self.nativeAvailable { Task { await nativeLogin.smsLogin(phone: digits(phone), code: digits(code)) } }
                else { page.login(phone: digits(phone), code: digits(code)) }
            } label: {
                Group { if smsBusy { ProgressView() } else { Text("登录").bold() } }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(digits(phone).count != 11 || digits(code).count < 4 || smsBusy)
            .accessibilityIdentifier("douyin.login.submit")
        }
    }


    private var smsCountdown: Int { Self.nativeAvailable ? nativeLogin.smsCooldown : page.countdown }
    private var smsBusy: Bool { Self.nativeAvailable ? nativeLogin.smsBusy : page.busy }


    private var nativeForm: some View {
        VStack(spacing: 14) {
            switch nativeLogin.phase {
            case .done:
                Label("登录成功", systemImage: "checkmark.circle.fill").font(.headline)
            case .failed(let why):
                Text(why).font(.footnote).foregroundStyle(theme.status.danger.color(for: scheme))
                Button("重试", systemImage: "arrow.clockwise") { Task { await nativeLogin.start() } }
                    .buttonStyle(.bordered)
            case .idle:
                ProgressView("正在准备…").frame(height: 240)
            case .loading:
                ProgressView("正在取二维码…").frame(height: 240)
            case .mfa:
                VStack(alignment: .leading, spacing: 12) {
                    Text("需要短信安全验证").font(.headline)
                    Text(nativeLogin.mfaHint).font(.footnote).foregroundStyle(.secondary)
                        .accessibilityIdentifier("douyin.login.mfa.hint")
                    HStack(spacing: 10) {
                        TextField("短信验证码", text: $mfaCode)
                            .keyboardType(.numberPad).textContentType(.oneTimeCode)
                            .accessibilityIdentifier("douyin.login.mfa.code")
                        Button(nativeLogin.mfaCooldown > 0 ? "\(nativeLogin.mfaCooldown)s 后重发" : "重新发送") {
                            Task { await nativeLogin.sendMfaCode() }
                        }
                        .disabled(nativeLogin.mfaCooldown > 0 || nativeLogin.mfaBusy)
                        .accessibilityIdentifier("douyin.login.mfa.resend")
                    }
                    .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: WuWeiDesign.Spacing.md))
                    if !nativeLogin.mfaError.isEmpty {
                        Text(nativeLogin.mfaError).font(.footnote).foregroundStyle(theme.status.danger.color(for: scheme))
                            .accessibilityIdentifier("douyin.login.mfa.error")
                    }
                    Button {
                        Task { await nativeLogin.submitMfaCode(mfaCode) }
                    } label: {
                        Group { if nativeLogin.mfaBusy { ProgressView() } else { Text("确认验证").bold() } }
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(mfaCode.filter(\.isNumber).count < 4 || nativeLogin.mfaBusy)
                    .accessibilityIdentifier("douyin.login.mfa.submit")
                }
            case .waiting, .scanned:
                if let d = nativeLogin.qrImage, let img = UIImage(data: d) {
                    Image(uiImage: img).interpolation(.none).resizable().scaledToFit()
                        .frame(width: 240, height: 240)
                        .padding(10).background(Color.white, in: RoundedRectangle(cornerRadius: WuWeiDesign.Spacing.lg))
                        .accessibilityIdentifier("douyin.login.native.qr")
                }
                Text(nativeLogin.phase == .scanned ? "已扫码，正在登录…" : "用另一台手机扫码登录")
                    .font(.headline)
                    .accessibilityIdentifier("douyin.login.native.status")
            }
            Text("拿另一台已登录抖音的手机，打开抖音 App 左上角「扫一扫」，对准这块屏幕上的二维码，在那台手机上确认。二维码过期会自动换新。")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .task { if nativeLogin.phase == .idle { await nativeLogin.start() } }
    }

    private func digits(_ s: String) -> String { s.filter(\.isNumber) }
}


enum DYLoginState {
    @MainActor static func sessionValue() async -> String? {
        let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        return cookies.first { $0.name == "sessionid" && $0.domain.hasSuffix("douyin.com") && !$0.value.isEmpty }?.value
    }
    @MainActor static func hasSession() async -> Bool { await sessionValue() != nil }
}


@MainActor
final class DYLoginPage: NSObject, ObservableObject, WKNavigationDelegate {
    static let url = URL(string: "https://www.douyin.com/login_page?service=https%3A%2F%2Fwww.douyin.com")!

    @Published var qr: UIImage?
    @Published var qrStatus: String?
    @Published var message: String?
    @Published var busy = false
    @Published var countdown = 0
    @Published var loggedIn = false

    @Published var savingTrust = false

    @Published var needsWeb = false

    @Published var askScan = false
    private var loginClickedAt: Date?



    private var baseline: String??

    let web: WKWebView
    private var poll: Timer?
    private var ready = false
    private var pending: [String] = []

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        DYTrustLogin.install(in: cfg)
        DYKeyStateProbe.install(in: cfg, tag: "login")
        DYWebErrorProbe.install(in: cfg, tag: "login")
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 760), configuration: cfg)
        web.customUserAgent = DouyinWeb.userAgent
        super.init()
        web.navigationDelegate = self
        #if DEBUG

        web.configuration.userContentController.addUserScript(WKUserScript(source: #"""
        (() => {
          const hit = u => /passport\/web\/(send_code|sms_login|user\/login|validate_code)/.test(String(u));
          const red = s => String(s || '').replace(/1[3-9]\d{9}/g, '<phone>').replace(/("(ticket|verify_ticket|mobile|code)":")[^"]+/g, '$1<r>').slice(0, 260);
          const push = m => { window.__ddNet = (window.__ddNet || []).concat([m]).slice(-20); };
          const oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function (m, u) { this.__du = String(u); return oo.apply(this, arguments); };
          XMLHttpRequest.prototype.send = function () {
            if (hit(this.__du)) {
              const path = this.__du.split('?')[0].replace(/^https?:\/\/[^/]+/, '');
              push('req ' + path);
              this.addEventListener('loadend', () => push('resp ' + path + ' http=' + this.status + ' ' + red(this.responseText)));
            }
            return os.apply(this, arguments);
          };
          const of = window.fetch;
          window.fetch = function (u) {
            const url = String(u && u.url || u);
            if (!hit(url)) return of.apply(this, arguments);
            const path = url.split('?')[0].replace(/^https?:\/\/[^/]+/, '');
            push('req(fetch) ' + path);
            return of.apply(this, arguments).then(r => { r.clone().text().then(t => push('resp ' + path + ' http=' + r.status + ' ' + red(t))); return r; },
                                                   e => { push('err ' + path + ' ' + e); throw e; });
          };
        })();
        """#, injectionTime: .atDocumentStart, forMainFrameOnly: false))

        if ProcessInfo.processInfo.environment["RETIK_LOGIN_DRYRUN"] == "1" {
            web.configuration.userContentController.addUserScript(WKUserScript(source: #"""
            (() => {
              const block = u => /passport\/web\/(send_code|sms_login|user\/login)/.test(String(u));
              const oo = XMLHttpRequest.prototype.open, os = XMLHttpRequest.prototype.send, oh = XMLHttpRequest.prototype.setRequestHeader;
              XMLHttpRequest.prototype.open = function (m, u) { this.__u = String(u); this.__h = {}; return oo.apply(this, arguments); };
              XMLHttpRequest.prototype.setRequestHeader = function (k, v) { (this.__h = this.__h || {})[k] = v; return oh.apply(this, arguments); };
              XMLHttpRequest.prototype.send = function (reqBody) {
                if (block(this.__u)) {
                  window.__ddDry = (window.__ddDry || []).concat(this.__u.split('?')[0]);

                  window.__ddCap = (window.__ddCap || []).concat([JSON.stringify({url: this.__u, headers: this.__h || {}, body: String(reqBody || ''), cookie: document.cookie})]);

                  if (!/send_code/.test(this.__u)) { setTimeout(() => { location.href = 'https://www.douyin.com/jingxuan'; }, 2600); return; }

                  const x = this, body = JSON.stringify({message: 'success', data: {}, error_code: 0});
                  Object.defineProperty(x, 'readyState', {value: 4}); Object.defineProperty(x, 'status', {value: 200});
                  Object.defineProperty(x, 'responseText', {value: body}); Object.defineProperty(x, 'response', {value: body});
                  setTimeout(() => { x.onreadystatechange && x.onreadystatechange(); x.onload && x.onload(); x.dispatchEvent(new Event('load')); x.dispatchEvent(new Event('loadend')); }, 50);
                  return;
                }
                return os.apply(this, arguments);
              };
              const of = window.fetch;
              window.fetch = function (u, init) {
                if (block(u && u.url || u)) {
                  window.__ddDry = (window.__ddDry || []).concat(String(u && u.url || u).replace(/\?.*/, ''));
                  window.__ddCap = (window.__ddCap || []).concat([JSON.stringify({url: String(u && u.url || u), headers: (init && init.headers) || {}, body: String((init && init.body) || ''), cookie: document.cookie, via: 'fetch'})]);
                  return new Promise(() => {});
                }
                return of.apply(this, arguments);
              };
            })();
            """#, injectionTime: .atDocumentStart, forMainFrameOnly: false))
            web.configuration.userContentController.add(DYLoginCapture(), name: "ddLoginCap")
        }
        #endif
        Task { @MainActor in
            #if DEBUG

            if ProcessInfo.processInfo.environment["RETIK_STALE_SESSION"] == "1", await DYLoginState.sessionValue() == nil,
               let c = HTTPCookie(properties: [.domain: ".douyin.com", .path: "/", .name: "sessionid", .value: "stale0000",
                                               .expires: Date().addingTimeInterval(86400)]) {
                await WKWebsiteDataStore.default().httpCookieStore.setCookie(c)
            }
            #endif
            let v = await DYLoginState.sessionValue()
            self.baseline = .some(v)
            DYLiveModel.log("DDAPPLOGIN baseline sessionid=\(v == nil ? "none" : "old")")
        }
        web.load(URLRequest(url: Self.url))
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    deinit { poll?.invalidate() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        DYWebErrorProbe.nativeFailure("login.navigation", web: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        DYWebErrorProbe.nativeFailure("login.provisional", web: webView, error: error)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = webView.url?.path.hasPrefix("/login_page") == true
        DYLiveModel.log("DDAPPLOGIN page \(webView.url?.path ?? "-") ready=\(ready)")
        if ready { let p = pending; pending = []; p.forEach { run($0) } }

        else { Task { await confirmLogin() } }
    }

    func sendCode(phone: String) {
        message = nil
        run(Self.js(fillPhone: phone) + #"""
        const send = find(/获取验证码|重新发送/);
        if (!send) return 'no-send';
        const r = send.getBoundingClientRect();
        send.dispatchEvent(new MouseEvent('mousedown', {bubbles: true, cancelable: true, view: window, clientX: r.x + 4, clientY: r.y + 4, button: 0}));
        return 'sent';
        """#, tag: "send")
    }

    func login(phone: String, code: String) {
        message = nil; busy = true

        guard ready else { Task { await confirmLogin() }; return }
        run(Self.js(fillPhone: phone) + #"""
        const ci = [...document.querySelectorAll('input')].find(i => /验证码/.test(i.placeholder || ''));
        if (!ci) return 'no-code-input';
        set(ci, "\#(code)");
        await new Promise(r => setTimeout(r, 300));
        const btn = [...document.querySelectorAll('div,button')].find(e => e.childElementCount === 0 && vis(e) && (e.innerText || '').trim() === '登录');
        if (!btn) return 'no-login';
        btn.click();
        return 'clicked';
        """#, tag: "login")
        loginClickedAt = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.busy = false }
    }

    func showCodeTab() { run(Self.base + "const t = find(/^验证码登录$/); if (t) t.click(); return 'tab';", tag: "tab") }

    func showQR(refresh: Bool = false) {
        if refresh { qr = nil; qrStatus = nil }
        run(Self.base + #"""
        const t = find(/^扫码登录$/); if (t) t.click();
        const again = find(/刷新|重新获取|点击刷新/); if (again) again.click();
        return 'qr';
        """#, tag: "qr")
    }


    private func tick() {
        guard !loggedIn else { return }

        Task { if await self.hasNewSession() { await self.confirmLogin() } }
        guard ready else { return }
        web.callAsyncJavaScript(Self.base + #"""
        const qrs = [...document.querySelectorAll('img')].filter(i => String(i.src).startsWith('data:image/png') && i.naturalWidth >= 100);
        const qrImg = qrs.filter(vis).pop() || qrs[0];
        const leaf = [...document.querySelectorAll('*')].filter(e => e.childElementCount === 0 && vis(e) && e.innerText && e.innerText.trim().length < 40).map(e => e.innerText.trim());
        const cd = leaf.map(t => (t.match(/^(\d+)s后重新发送$/) || [])[1]).find(Boolean);
        const tip = leaf.find(t => /错误|有误|频繁|失败|过期|不正确|格式|稍后|上限|异常|风险/.test(t));
        const qrTip = leaf.find(t => /扫码成功|已扫码|确认登录|已失效|二维码已过期|刷新/.test(t));
        const frames = [...document.querySelectorAll('iframe')].filter(f => { const r = f.getBoundingClientRect(); return r.width > 200 && r.height > 150; }).length;
        const scanAsk = leaf.find(t => /扫码验证|扫码确认|请使用抖音.*扫|抖音App扫码|扫一扫验证/.test(t)) || null;
        const verify = !scanAsk && (frames > 0 || leaf.some(t => /安全验证|身份验证|拖动|滑块|请完成验证/.test(t)));
        return JSON.stringify({
          path: location.pathname,
          qr: qrImg ? qrImg.src : null, cd: cd ? Number(cd) : 0, tip: tip || null, qrTip: qrTip || null, verify,
          dry: window.__ddDry || [], scanAsk, cap: (window.__ddCap || []).splice(0), net: (window.__ddNet || []).splice(0),
          toast: leaf.filter(t => /验证码|频繁|失败|错误|稍后|风险|异常|上限|安全/.test(t)).slice(0, 4).join('|'),
          seen: leaf.slice(0, 60).join('|'),
          boxes: [...document.querySelectorAll('img,canvas,iframe')].filter(e => { const r = e.getBoundingClientRect(); return r.width > 100 && r.height > 100; })
                   .map(e => e.tagName + ':' + Math.round(e.getBoundingClientRect().width) + 'x' + Math.round(e.getBoundingClientRect().height) + ':' + String(e.src || '').slice(0, 40)).join(',')
        });
        """#, arguments: [:], in: nil, in: .page) { [weak self] r in
            guard let self, case .success(let v) = r, let s = v as? String,
                  let d = s.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            self.apply(j)
        }
    }

    private func apply(_ j: [String: Any]) {
        let path = j["path"] as? String ?? ""


        if !path.isEmpty && !path.hasPrefix("/login_page") {
            Task { await self.confirmLogin() }
            return
        }
        #if DEBUG
        if let dry = j["dry"] as? [String], dry.count != lastDry { lastDry = dry.count; DYLiveModel.log("DDAPPLOGIN dry " + dry.joined(separator: ",")) }
        for n in (j["net"] as? [Any]) ?? [] { DYLiveModel.log("DDAPPLOGIN net \(n)") }
        if let t = j["toast"] as? String, !t.isEmpty, t != lastToast { lastToast = t; DYLiveModel.log("DDAPPLOGIN text \(t)") }
        if let caps = j["cap"] as? [Any], !caps.isEmpty {
            for c in caps { DYLoginCapture.write((c as? String) ?? String(describing: c)) }
        }
        #endif
        if loginClickedAt != nil, let seen = j["seen"] as? String {
            let snap = seen + " ## " + (j["boxes"] as? String ?? "")
            if snap != lastSeen { lastSeen = snap; DYLiveModel.log("DDAPPLOGIN after-login path=\(path) " + String(snap.prefix(900))) }
        }
        countdown = j["cd"] as? Int ?? 0
        if let t = j["tip"] as? String, t != message {
            Task {
                if await self.hasNewSession() { await self.confirmLogin() }
                else { self.message = t; self.busy = false; DYLiveModel.log("DDAPPLOGIN tip " + t) }
            }
        }
        qrStatus = j["qrTip"] as? String
        if let t = j["scanAsk"] as? String, loginClickedAt != nil, !askScan {
            askScan = true; busy = false
            qrStatus = t
            DYLiveModel.log("DDAPPLOGIN scan-ask " + t)
        }
        if (j["verify"] as? Bool) == true, !needsWeb { needsWeb = true; busy = false }
        if let src = j["qr"] as? String, src != lastQR,
           let b64 = src.split(separator: ",").last, let data = Data(base64Encoded: String(b64)),
           let img = UIImage(data: data) {
            lastQR = src
            qr = img
        }
    }
    private var lastQR: String?
    private var lastDry = 0
    private var lastToast = ""
    private var lastSeen = ""



    private var confirming = false
    private func confirmLogin() async {
        guard !loggedIn, !savingTrust, !confirming else { return }
        confirming = true
        defer { confirming = false }
        var ok = await hasNewSession()

        if !ok, web.url?.path.hasPrefix("/login_page") != true {
            for _ in 0..<3 where !ok { try? await Task.sleep(for: .seconds(1)); ok = await hasNewSession() }
        }
        guard !loggedIn else { return }
        DYLiveModel.log("DDAPPLOGIN confirm newSession=\(ok) path=\(web.url?.path ?? "-")")
        if ok {
            poll?.invalidate()

            message = nil; busy = true; savingTrust = true
            let clicked = await DYTrustLogin.waitClicked(in: web, seconds: 7)
            DYLiveModel.log("DDTRUST login-page clicked=\(clicked) path=\(web.url?.path ?? "-")")
            savingTrust = false; busy = false; loggedIn = true



            let web = await DYLoginState.sessionValue()
            if web == nil || web != DYCookieJar.shared.value("sessionid") {
                DYCookieJar.dropNativeSession(reason: "web-login")
            }
            DYAccountStore.sessionDidChange()
        }
        else if web.url?.path.hasPrefix("/login_page") != true {

            busy = false
            message = "没登录上，请重新获取验证码再试"
            web.load(URLRequest(url: Self.url))
        }
    }

    private func hasNewSession() async -> Bool {
        let now = await DYLoginState.sessionValue()
        guard case .some(let base) = baseline else { return false }
        return now != nil && now != base
    }

    private func run(_ js: String, tag: String = "") {
        guard ready else { pending.append(js); return }
        web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { r in
            if case .success(let v) = r { DYLiveModel.log("DDAPPLOGIN \(tag) -> \(String(describing: v ?? "nil"))") }
            if case .failure(let e) = r { DYLiveModel.log("DDAPPLOGIN \(tag) err \(e.localizedDescription)") }
        }
    }

    private static let base = #"""
    const vis = e => { const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0; };
    const find = re => [...document.querySelectorAll('span,div,a,p,button')].find(e => e.childElementCount === 0 && vis(e) && re.test((e.innerText || '').trim()));
    const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
    const set = (i, v) => { i.focus(); setter.call(i, v); i.dispatchEvent(new Event('input', {bubbles: true})); i.dispatchEvent(new Event('change', {bubbles: true})); };

    """#

    private static func js(fillPhone phone: String) -> String {
        base + """
        { const t = find(/^验证码登录$/); if (t) t.click(); }
        await new Promise(r => setTimeout(r, 200));
        const pi = [...document.querySelectorAll('input')].find(i => /手机号/.test(i.placeholder || ''));
        if (!pi) return 'no-phone-input';
        if (pi.value.replace(/\\s/g, '') !== '\(phone)') { set(pi, '\(phone)'); await new Promise(r => setTimeout(r, 300)); }

        """
    }
}

#if DEBUG


final class DYLoginCapture: NSObject, WKScriptMessageHandler {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        if let s = m.body as? String { Self.write(s) }
    }
    static func write(_ s: String) {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ddlogincap.txt")
        let line = "\(Date()) \(s)\n"
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: u) }
        DYLiveModel.log("DDAPPLOGIN cap len=\(s.count)")
    }
}
#endif


private struct DYLoginWebHost: UIViewRepresentable {
    let page: DYLoginPage
    func makeUIView(context: Context) -> WKWebView { page.web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
