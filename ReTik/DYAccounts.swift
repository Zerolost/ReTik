import Foundation
import Security
import SwiftUI
import WebKit





struct DYSavedAccount: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var avatar: String?
    var secUid: String
    var savedAt: Date
}

@MainActor
final class DYAccountStore: ObservableObject {
    static let shared = DYAccountStore()
    @Published private(set) var accounts: [DYSavedAccount] = []

    @Published private(set) var currentID: String?

    private static let listKey = "retik_accounts_v1"
    private static let currentKey = "retik_account_current_v1"
    private static let service = "com.zerolost.retik.accounts"

    init() {
        if let d = UserDefaults.standard.data(forKey: Self.listKey),
           let a = try? JSONDecoder().decode([DYSavedAccount].self, from: d) { accounts = a }
        currentID = UserDefaults.standard.string(forKey: Self.currentKey)
    }

    #if DEBUG
    private var seeded = false

    func seedFakeAccountsIfNeeded() {
        guard ProcessInfo.processInfo.environment["RETIK_FAKE_ACCOUNTS"] == "1", !seeded else { return }
        seeded = true
        accounts.removeAll { $0.id == "1001" || $0.id == "1002" }
        for (uid, name) in [("1001", "测试账号甲"), ("1002", "测试账号乙")] {
            let c: [[String: Any]] = [["name": "sessionid", "value": "fake-\(uid)", "domain": ".douyin.com", "path": "/",
                                       "secure": true, "httpOnly": true, "expires": Date().addingTimeInterval(86400).timeIntervalSince1970]]
            if let d = try? JSONSerialization.data(withJSONObject: c) { Self.keychainSet(d, account: uid) }

            let extras = DYAccountLoginExtras(webStorage: ["security-sdk/dd_fake_\(uid)": "fake-\(uid)"])
            if let d = try? JSONEncoder().encode(extras) { Self.keychainSet(d, account: Self.extrasAccount(uid)) }
            accounts.append(DYSavedAccount(id: uid, name: name, avatar: nil, secUid: "sec\(uid)", savedAt: Date()))
        }
        persist()
    }

    static func debugSessionValue() async -> String? {
        await douyinCookies().first { $0.name == "sessionid" }?.value
    }
    #endif




    func remember(_ user: DYUser) async {
        guard !user.uid.isEmpty else { return }
        let cookies = await Self.douyinCookies()
        guard cookies.contains(where: { $0.name == "sessionid" && !$0.value.isEmpty }) else { return }
        guard let blob = Self.encode(cookies) else { return }
        Self.keychainSet(blob, account: user.uid)
        await Self.saveExtras(uid: user.uid, cookies: cookies)
        let entry = DYSavedAccount(id: user.uid, name: user.name, avatar: user.avatar, secUid: user.secUid, savedAt: Date())
        if let i = accounts.firstIndex(where: { $0.id == user.uid }) { accounts[i] = entry } else { accounts.append(entry) }
        currentID = user.uid
        persist()
        DYLiveModel.log("DDACCOUNT remember uid=…\(user.uid.suffix(4)) n=\(accounts.count) cookies=\(cookies.count)")
    }





    func switchTo(_ account: DYSavedAccount) async -> Bool {
        guard let blob = Self.keychainGet(account: account.id), let cookies = Self.decode(blob), !cookies.isEmpty else {
            DYLiveModel.log("DDACCOUNT switch missing uid=…\(account.id.suffix(4))")
            return false
        }

        await refreshCurrentSnapshot()
        let extras = Self.loadExtras(account.id)
        await Self.clearDouyinSession()
        Self.clearNativeLogin()
        let store = WKWebsiteDataStore.default().httpCookieStore
        for c in cookies { await store.setCookie(c) }
        if extras.hasNativeLogin { Self.importNativeLogin(extras) }
        let restored = await Self.restoreWebStorage(extras.webStorage)
        currentID = account.id
        persist()
        Self.clearAccountCaches()
        DYLiveModel.log("DDACCOUNT switch uid=…\(account.id.suffix(4)) cookies=\(cookies.count) \(extras.logSummary) webRestored=\(restored.map(String.init) ?? "fail")")
        #if DEBUG
        DYLiveModel.log("DDACCOUNT now sessionid=\(await Self.debugSessionValue() ?? "none")")
        #endif
        return true
    }




    func signOut(forget: Bool = false) async {
        let leaving = currentID
        let scope = DYMessageCache.scope(of: await Self.douyinCookies())
        if !forget { await refreshCurrentSnapshot() }
        await Self.clearDouyinSession()

        Self.clearNativeLogin()
        currentID = nil
        if forget {
            if let id = leaving { Self.forget(id) }
            accounts.removeAll { $0.id == leaving }
            DYMessageCache.purge(scope: scope)
        }
        persist()
        Self.clearAccountCaches()
        DYLiveModel.log("DDACCOUNT sign-out forget=\(forget) n=\(accounts.count)")
        #if DEBUG
        DYLiveModel.log("DDACCOUNT now sessionid=\(await Self.debugSessionValue() ?? "none")")
        #endif
    }


    func remove(_ account: DYSavedAccount) {
        if let blob = Self.keychainGet(account: account.id, quiet: true), let cookies = Self.decode(blob) {
            DYMessageCache.purge(scope: DYMessageCache.scope(of: cookies))
        }
        Self.forget(account.id)
        accounts.removeAll { $0.id == account.id }
        persist()
        DYLiveModel.log("DDACCOUNT remove uid=…\(account.id.suffix(4)) n=\(accounts.count)")
    }

    private static func forget(_ id: String) {
        keychainDelete(account: id)
        keychainDelete(account: extrasAccount(id))
    }


    private func refreshCurrentSnapshot() async {
        guard let id = currentID, accounts.contains(where: { $0.id == id }) else { return }
        let cookies = await Self.douyinCookies()
        guard cookies.contains(where: { $0.name == "sessionid" && !$0.value.isEmpty }), let blob = Self.encode(cookies) else { return }
        Self.keychainSet(blob, account: id)
        await Self.saveExtras(uid: id, cookies: cookies)
    }



    static func extrasAccount(_ uid: String) -> String { uid + "#extras" }

    private static func loadExtras(_ uid: String) -> DYAccountLoginExtras {
        keychainGet(account: extrasAccount(uid), quiet: true)
            .flatMap { try? JSONDecoder().decode(DYAccountLoginExtras.self, from: $0) } ?? DYAccountLoginExtras()
    }


    private static func captureExtras(cookies: [HTTPCookie]) async -> DYAccountLoginExtras {
        var out = DYAccountLoginExtras()
        if let web = DouyinBridge.primary?.web, web.url?.host == "www.douyin.com",
           let raw = try? await web.callAsyncJavaScript(DYWebStorageScript.read, contentWorld: .page) as? [String: Any] {
            out.webStorage = DYAccountLoginExtras.filterWebStorage(raw)
        }
        let session = cookies.first { $0.name == "sessionid" }?.value
        if let st = DYNativeTicket.exportState(), let jarSession = DYCookieJar.shared.value("sessionid"), jarSession == session {
            out.nativeJar = DYCookieJar.shared.cookies
            out.nativeTicket = st.ticket
            out.nativeKey = st.key
        }
        return out
    }

    private static func saveExtras(uid: String, cookies: [HTTPCookie]) async {
        let merged = loadExtras(uid).merging(newer: await captureExtras(cookies: cookies))
        guard let d = try? JSONEncoder().encode(merged) else { return }
        keychainSet(d, account: extrasAccount(uid))
        DYLiveModel.log("DDACCOUNT extras saved uid=…\(uid.suffix(4)) \(merged.logSummary)")
    }


    private static func clearNativeLogin() {
        DYCookieJar.dropNativeSession(reason: "account-change")
        DYNativeIM.shared.resetForAccountChange()
    }

    private static func importNativeLogin(_ e: DYAccountLoginExtras) {
        guard let jar = e.nativeJar, let ticket = e.nativeTicket, let key = e.nativeKey else { return }
        DYCookieJar.shared.replaceAll(jar)
        DYNativeTicket.importState(ticket: ticket, key: key)
        DYNativeCookies.invalidate()
        DYTicketStore.invalidate()
    }




    private static func restoreWebStorage(_ entries: [String: String]) async -> Int? {
        guard !entries.isEmpty else { return 0 }
        let writer = DYWebStorageWriter()
        return await writer.write(entries)
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(accounts) { UserDefaults.standard.set(d, forKey: Self.listKey) }
        UserDefaults.standard.set(currentID, forKey: Self.currentKey)
    }



    static func douyinCookies() async -> [HTTPCookie] {
        await WKWebsiteDataStore.default().httpCookieStore.allCookies().filter { isDouyin($0.domain) }
    }

    private static func isDouyin(_ domain: String) -> Bool {
        let d = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return ["douyin.com", "iesdouyin.com", "amemv.com", "snssdk.com"].contains { d == $0 || d.hasSuffix("." + $0) }
    }


    static func clearDouyinSession() async {

        DYSessionWatch.shared.suppressed += 1
        defer { Task { @MainActor in try? await Task.sleep(for: .seconds(2)); DYSessionWatch.shared.suppressed -= 1 } }

        DYCookieJar.dropNativeSession(reason: "clear-session")
        let store = WKWebsiteDataStore.default()
        for c in await store.httpCookieStore.allCookies() where isDouyin(c.domain) {
            await store.httpCookieStore.deleteCookie(c)
        }
        let types: Set<String> = [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage, WKWebsiteDataTypeIndexedDBDatabases]
        let records = await store.dataRecords(ofTypes: types).filter { isDouyin($0.displayName) }
        await store.removeData(ofTypes: types, for: records)
    }


    static func clearAccountCaches() {
        DYChatSnapshotCache.shared.clearAll()
        sessionDidChange()
    }




    static func sessionDidChange() {
        DYMessageCache.shared.invalidateScope()
        Task { @MainActor in
            await DYMessageCache.shared.prepare()
            DYLiveModel.log("DDACCOUNT session changed → message scope rechecked")
        }
    }

    private static func encode(_ cookies: [HTTPCookie]) -> Data? {
        let arr: [[String: Any]] = cookies.map { c in
            var p: [String: Any] = ["name": c.name, "value": c.value, "domain": c.domain, "path": c.path,
                                    "secure": c.isSecure, "httpOnly": c.isHTTPOnly]
            if let e = c.expiresDate { p["expires"] = e.timeIntervalSince1970 }
            if let s = c.sameSitePolicy?.rawValue { p["sameSite"] = s }
            return p
        }
        return try? JSONSerialization.data(withJSONObject: arr)
    }

    private static func decode(_ d: Data) -> [HTTPCookie]? {
        guard let arr = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { return nil }
        return arr.compactMap { p in
            var props: [HTTPCookiePropertyKey: Any] = [.name: p["name"] ?? "", .value: p["value"] ?? "",
                                                      .domain: p["domain"] ?? "", .path: p["path"] ?? "/"]
            if (p["secure"] as? Bool) == true { props[.secure] = "TRUE" }
            if (p["httpOnly"] as? Bool) == true { props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            if let e = p["expires"] as? Double { props[.expires] = Date(timeIntervalSince1970: e) }
            if let s = p["sameSite"] as? String { props[.sameSitePolicy] = s }
            return HTTPCookie(properties: props)
        }
    }



    private static func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func keychainSet(_ data: Data, account: String) {
        let q = baseQuery(account)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var st = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        if st == errSecItemNotFound { st = SecItemAdd(q.merging(attrs) { $1 } as CFDictionary, nil) }
        if st != errSecSuccess { DYLiveModel.log("DDACCOUNT keychain set status=\(st)") }
    }

    private static func keychainGet(account: String, quiet: Bool = false) -> Data? {
        var q = baseQuery(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st != errSecSuccess, !(quiet && st == errSecItemNotFound) { DYLiveModel.log("DDACCOUNT keychain get status=\(st)") }
        return st == errSecSuccess ? out as? Data : nil
    }

    private static func keychainDelete(account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }
}

extension Notification.Name {

    static let dyOpenAccounts = Notification.Name("retik.openAccounts")
}


struct DYAccountsScreen: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = DYAccountStore.shared

    let onChanged: () -> Void

    let onAddAccount: () -> Void
    @State private var working: String?
    @State private var failed: String?
    @State private var confirmSignOut = false
    @State private var removing: DYSavedAccount?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.accounts) { a in
                        Button {
                            guard a.id != store.currentID, working == nil else { return }
                            working = a.id
                            Task {
                                let ok = await store.switchTo(a)
                                working = nil
                                if ok { onChanged(); dismiss() }
                                else { failed = "「\(a.name)」的登录已失效，请移除后重新添加" }
                            }
                        } label: { row(a) }
                        .accessibilityIdentifier("douyin.account.\(a.id)")
                        .swipeActions {
                            Button("移除", role: .destructive) { removing = a }
                        }
                    }
                } header: { Text("已保存的账号") } footer: {
                    Text("登录过的账号会存在这台手机上，点一下直接切换，不用重新输验证码。抖音那边登录失效后需要重新添加。")
                }
                Section {
                    Button("添加账号", systemImage: "person.badge.plus") { onAddAccount(); dismiss() }
                        .accessibilityIdentifier("douyin.account.add")
                    if store.currentID != nil {
                        Button("退出当前账号", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmSignOut = true }
                            .accessibilityIdentifier("douyin.account.signout")
                    }
                }
                if let failed { Section { Text(failed).foregroundStyle(.red).font(.footnote) } }
            }
            #if DEBUG
            .onAppear { store.seedFakeAccountsIfNeeded() }
            #endif
            .navigationTitle("账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭", systemImage: "xmark") { dismiss() } } }
            .confirmationDialog("退出当前账号？", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("退出", role: .destructive) {
                    Task { await store.signOut(forget: true); onChanged(); dismiss() }
                }
            } message: { Text("会删除这个账号在本机的登录信息和消息缓存，下次要重新登录。") }
            .confirmationDialog("移除「\(removing?.name ?? "")」？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button("移除", role: .destructive) { if let r = removing { store.remove(r) }; removing = nil }
            } message: { Text("会删除这个账号在本机的登录信息和消息缓存，下次要重新登录。") }
        }
    }

    private func row(_ a: DYSavedAccount) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: a.avatar.flatMap(URL.init(string:))) { img in img.resizable().scaledToFill() }
                placeholder: { Color.primary.opacity(0.1) }
                .frame(width: 40, height: 40).clipShape(Circle())
            Text(a.name).foregroundStyle(.primary)
            Spacer()
            if working == a.id { ProgressView() }
            else if a.id == store.currentID { Image(systemName: "checkmark").foregroundStyle(.tint) }
        }
    }
}



@MainActor
final class DYWebStorageWriter: NSObject, WKNavigationDelegate {
    private var web: WKWebView?
    private var loaded: CheckedContinuation<Bool, Never>?

    func write(_ entries: [String: String]) async -> Int? {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: cfg)
        web.navigationDelegate = self
        self.web = web
        defer { web.navigationDelegate = nil; self.web = nil }
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            loaded = c
            web.loadHTMLString("<!doctype html><title></title>", baseURL: URL(string: "https://www.douyin.com/")!)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                self?.finish(false)
            }
        }
        guard ok else { DYLiveModel.log("DDACCOUNT web-storage page-timeout"); return nil }
        do {
            let n = try await web.callAsyncJavaScript(DYWebStorageScript.write, arguments: ["entries": entries], contentWorld: .page)
            return (n as? NSNumber)?.intValue
        } catch {
            DYLiveModel.log("DDACCOUNT web-storage write-failed \(String(describing: (error as? WKError)?.code))")
            return nil
        }
    }

    private func finish(_ ok: Bool) {
        guard let c = loaded else { return }
        loaded = nil
        c.resume(returning: ok)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
}
