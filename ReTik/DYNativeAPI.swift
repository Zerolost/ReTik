

import Foundation
import WebKit

enum DYNative {

    static let enabledKey = "retik_native_api_v1"
    static var enabled: Bool {
        if let v = UserDefaults.standard.object(forKey: enabledKey) as? Bool { return v }
        return true
    }


    static let nativeOnlyKey = "retik_native_only_v1"
    static var nativeOnly: Bool { UserDefaults.standard.bool(forKey: nativeOnlyKey) }



    static let writeKey = "retik_native_write_v1"


    @MainActor static var writeEnabled: Bool {
        guard DYNativeTicket.hasTicket else { return false }
        if let v = UserDefaults.standard.object(forKey: writeKey) as? Bool { return v }
        return true
    }



    static let imSendKey = "retik_native_im_send_v1"
    static var imSendEnabled: Bool { UserDefaults.standard.bool(forKey: imSendKey) }







    @MainActor static var userAgent: String { DYNativeTicket.hasTicket ? DYPassport.userAgent : DouyinWeb.userAgent }
    static let host = "https://www.douyin.com"

    @MainActor static var baseParams: [(String, String)] { DYNativeTicket.hasTicket ? chromeParams : safariParams }


    static let chromeParams: [(String, String)] = [
        ("device_platform", "webapp"), ("aid", "6383"), ("channel", "channel_pc_web"), ("pc_client_type", "1"),
        ("version_code", "190500"), ("version_name", "19.5.0"), ("cookie_enabled", "true"),
        ("screen_width", "1536"), ("screen_height", "864"), ("browser_language", "zh-CN"),
        ("browser_platform", "Win32"), ("browser_name", "Chrome"), ("browser_version", "131.0.0.0"),
        ("browser_online", "true"), ("engine_name", "Blink"), ("engine_version", "131.0.0.0"),
        ("os_name", "Windows"), ("os_version", "10"), ("cpu_core_num", "16"), ("device_memory", "8"),
        ("platform", "PC"), ("downlink", "10"), ("effective_type", "4g"), ("round_trip_time", "50"),
    ]


    static let safariParams: [(String, String)] = [
        ("device_platform", "webapp"), ("aid", "6383"), ("channel", "channel_pc_web"), ("pc_client_type", "1"),
        ("pc_libra_divert", "Mac"), ("update_version_code", "170400"), ("support_h265", "1"), ("support_dash", "0"),
        ("version_code", "170400"), ("version_name", "17.4.0"), ("cookie_enabled", "true"),
        ("screen_width", "1440"), ("screen_height", "900"), ("browser_language", "zh-CN"),
        ("browser_platform", "MacIntel"), ("browser_name", "Safari"), ("browser_version", "26.0"),
        ("browser_online", "true"), ("engine_name", "WebKit"), ("engine_version", "605.1.15"),
        ("os_name", "Mac OS"), ("os_version", "10.15.7"), ("cpu_core_num", "8"), ("device_memory", "8"),
        ("platform", "PC"), ("downlink", "10"), ("effective_type", "4g"), ("round_trip_time", "50"),
    ]

    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.timeoutIntervalForRequest = 12
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.*")
    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s }
    static func query(_ pairs: [(String, String)]) -> String { pairs.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&") }

    struct Response { let status: Int; let data: Data; let ms: Int }

    @MainActor static var lastBdturing = false

    @MainActor static var lastVerify = false

    @MainActor static var lastVerifyDecision: String?

    @MainActor static var lastReadCaptcha: (path: String, at: Date)?
    @MainActor static func readWasCaptcha(_ pathPrefix: String, within: TimeInterval = 15) -> Bool {
        guard let c = lastReadCaptcha else { return false }
        return c.path.hasPrefix(pathPrefix) && Date().timeIntervalSince(c.at) < within
    }

    enum Failure: LocalizedError {
        case noLogin, noTicket, http(Int), empty
        var errorDescription: String? {
            switch self {
            case .noLogin: "未登录"
            case .noTicket: "登录票据未就绪"
            case .http(let s): "HTTP \(s)"
            case .empty: "抖音返回空响应"
            }
        }
    }
}


@MainActor
enum DYNativeCookies {
    private static var cached: (at: Date, header: String, map: [String: String])?

    static func invalidate() { cached = nil }

    static func load(maxAge: TimeInterval = 20) async -> (header: String, map: [String: String]) {

        if DYNativeTicket.hasTicket, !(DYCookieJar.shared.value("sessionid") ?? "").isEmpty {
            return (DYCookieJar.shared.header, DYCookieJar.shared.cookies)
        }
        if let c = cached, Date().timeIntervalSince(c.at) < maxAge { return (c.header, c.map) }
        let all = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        var map: [String: String] = [:]

        for c in all where c.domain == "www.douyin.com" { map[c.name] = c.value }
        for c in all where c.domain == ".douyin.com" || c.domain == "douyin.com" { map[c.name] = c.value }
        let header = map.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
        cached = (Date(), header, map)
        return (header, map)
    }

    static func loggedIn() async -> Bool {
        let m = await load().map
        return !(m["sessionid"] ?? m["sessionid_ss"] ?? "").isEmpty
    }
}

extension DYNative {

    @MainActor
    static func get(_ path: String, _ extra: [(String, String)], referer: String, needsLogin: Bool = false) async throws -> Response {
        let ck = await DYNativeCookies.load()
        if needsLogin, (ck.map["sessionid"] ?? "").isEmpty { throw Failure.noLogin }
        var pairs = baseParams + extra
        if let ms = ck.map["msToken"], !ms.isEmpty { pairs.append(("msToken", ms)) }
        let uifid = ck.map["UIFID"] ?? ck.map["UIFID_TEMP"] ?? ""
        if !uifid.isEmpty { pairs.append(("uifid", uifid)) }
        if let fp = ck.map["s_v_web_id"], !fp.isEmpty { pairs.append(("verifyFp", fp)); pairs.append(("fp", fp)) }
        let qs = query(pairs)
        let url = URL(string: host + path + "?" + qs + "&a_bogus=" + enc(DYABogus.sign(query: qs, userAgent: userAgent)))!
        var r = URLRequest(url: url)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        r.setValue(referer, forHTTPHeaderField: "Referer")
        r.setValue(host, forHTTPHeaderField: "Origin")
        if !uifid.isEmpty { r.setValue(uifid, forHTTPHeaderField: "uifid") }
        r.setValue("1", forHTTPHeaderField: "x-tt-argus")
        if !DYDtrait.session.isEmpty { r.setValue(DYDtrait.session, forHTTPHeaderField: "x-tt-session-dtrait") }
        if !ck.header.isEmpty { r.setValue(ck.header, forHTTPHeaderField: "Cookie") }
        let t0 = Date()
        let (d, resp) = try await session.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        return Response(status: status, data: d, ms: Int(Date().timeIntervalSince(t0) * 1000))
    }



    @MainActor
    static func postForm(_ path: String, _ extra: [(String, String)], form: [(String, String)], referer: String,
                         ticketWeb: WKWebView?) async throws -> (Response, ticketResult: String?) {
        let ck = await DYNativeCookies.load()
        guard !(ck.map["sessionid"] ?? "").isEmpty else { throw Failure.noLogin }
        guard let tg = await DYSigning.headers(path: path, web: ticketWeb) else { throw Failure.noTicket }
        var pairs = baseParams + extra
        if let ms = ck.map["msToken"], !ms.isEmpty { pairs.append(("msToken", ms)) }
        let uifid = ck.map["UIFID"] ?? ck.map["UIFID_TEMP"] ?? ""
        if !uifid.isEmpty { pairs.append(("uifid", uifid)) }
        if let fp = ck.map["s_v_web_id"], !fp.isEmpty { pairs.append(("verifyFp", fp)); pairs.append(("fp", fp)) }
        if let wid = ck.map["webid"], !wid.isEmpty { pairs.append(("webid", wid)) }
        let qs = query(pairs)
        let body = query(form)
        let url = URL(string: host + path + "?" + qs + "&a_bogus=" + enc(DYABogus.sign(query: qs, form: body, userAgent: userAgent)))!
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.httpBody = Data(body.utf8)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        r.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        r.setValue(referer, forHTTPHeaderField: "Referer")
        r.setValue(host, forHTTPHeaderField: "Origin")
        r.setValue("DOWNGRADE", forHTTPHeaderField: "x-secsdk-csrf-token")
        r.setValue("1", forHTTPHeaderField: "x-tt-argus")
        if !uifid.isEmpty { r.setValue(uifid, forHTTPHeaderField: "uifid") }
        for (k, v) in tg { r.setValue(v, forHTTPHeaderField: k) }
        if !DYDtrait.session.isEmpty { r.setValue(DYDtrait.session, forHTTPHeaderField: "x-tt-session-dtrait") }
        r.setValue(ck.header, forHTTPHeaderField: "Cookie")
        let t0 = Date()
        let (d, resp) = try await session.data(for: r)
        let h = resp as? HTTPURLResponse
        lastBdturing = h?.value(forHTTPHeaderField: "X-Vc-Bdturing-Parameters") != nil
        lastVerify = h?.value(forHTTPHeaderField: "x-vc-bdturing-parameters") != nil
            || (h?.allHeaderFields.keys.contains { "\($0)".lowercased().contains("verify") } ?? false)
        let decision = h?.value(forHTTPHeaderField: "x-tt-verify-passport-decision")?.trimmingCharacters(in: .whitespaces)
        lastVerifyDecision = (decision?.isEmpty == false) ? decision : nil
        return (Response(status: h?.statusCode ?? -1, data: d, ms: Int(Date().timeIntervalSince(t0) * 1000)),
                h?.value(forHTTPHeaderField: "Bd-Ticket-Guard-Result"))
    }
}



private struct DYRawPublish: Decodable {
    let status_code: Int?
    let status_msg: String?
    let comment: DYRawComment?
}


enum DYNativePublishOutcome {

    case sent(DYComment)

    case notSent(String)

    case rejected(Int, String?)

    case unknown

    case needsVerify(String)
}

extension DYNative {
    @MainActor
    static func publishComment(_ awemeID: String, text: String, replyID: String?, replyToReplyID: String?,
                               ticketWeb: WKWebView?, op: String) async -> DYNativePublishOutcome {
        var form: [(String, String)] = [("aweme_id", awemeID), ("text", text), ("text_extra", "[]"),
                                        ("comment_send_celltime", "0"), ("comment_video_celltime", "0")]
        if let replyID, !replyID.isEmpty, replyID != "0" {
            form.append(("reply_id", replyID))
            form.append(("reply_to_reply_id", (replyToReplyID?.isEmpty == false ? replyToReplyID! : "0")))
        }
        let extra: [(String, String)] = [("app_name", "aweme"), ("enter_from", "video_detail"), ("previous_page", "video_detail")]
        let result: (Response, ticketResult: String?)
        do {
            result = try await postForm("/aweme/v1/web/comment/publish", extra, form: form,
                                        referer: host + "/video/" + awemeID, ticketWeb: ticketWeb)
        } catch let f as Failure {
            DYLiveModel.log("DDSEND comment op=\(op) phase=native-not-sent why=\(f)")
            return .notSent(f.localizedDescription)
        } catch {

            DYLiveModel.log("DDSEND comment op=\(op) phase=native-transport-unknown code=\((error as NSError).code)")
            return .unknown
        }
        let (r, tg) = result
        if r.data.isEmpty {
            DYLiveModel.log("DDSEND comment op=\(op) phase=native-empty hdrs=\(result.0.status) bdt=\(lastBdturing ? 1 : 0) verify=\(lastVerify ? 1 : 0) decision=\(lastVerifyDecision == nil ? 0 : 1)")
        }
        let p = try? JSONDecoder().decode(DYRawPublish.self, from: r.data)
        DYLiveModel.log("DDSEND comment op=\(op) phase=native-response http=\(r.status) code=\(p?.status_code.map(String.init) ?? "nil") tg=\(tg ?? "-") bytes=\(r.data.count) ms=\(r.ms)")
        if r.status == 200, p?.status_code == 0, let c = p?.comment?.model(topLevel: replyID == nil || replyID == "0"), !c.id.isEmpty {
            return .sent(c)
        }
        if let code = p?.status_code, code != 0 { return .rejected(code, p?.status_msg) }
        if r.data.isEmpty, let decision = lastVerifyDecision { return .needsVerify(decision) }
        return .unknown
    }
}




private struct DYRawCommentPage: Decodable {
    let status_code: Int?
    let comments: [DYRawComment]?
    let cursor: Int?
    let has_more: Int?
    let total: Int?
}

fileprivate struct DYRawURL: Decodable { let url_list: [String]?; let width: Double?; let height: Double? }
fileprivate struct DYRawImage: Decodable { let origin_url: DYRawURL?; let medium_url: DYRawURL?; let thumb_url: DYRawURL?; let crop_url: DYRawURL? }
fileprivate struct DYRawSticker: Decodable { let static_url: DYRawURL?; let animate_url: DYRawURL?; let width: Double?; let height: Double? }
fileprivate struct DYRawUser: Decodable { let nickname: String?; let sec_uid: String?; let uid: DYFlexID?; let avatar_thumb: DYRawURL? }


fileprivate struct DYFlexID: Decodable {
    let value: String?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = (s.isEmpty || s == "0") ? nil : s; return }
        if let n = try? c.decode(Int64.self) { value = (n > 0 && n <= 9_007_199_254_740_991) ? String(n) : nil; return }
        value = nil
    }
}

fileprivate struct DYRawComment: Decodable {
    let cid: DYFlexID?
    let text: String?
    let user: DYRawUser?
    let digg_count: Int?
    let create_time: Double?
    let reply_comment_total: Int?
    let ip_label: String?
    let user_digged: Int?
    let image_list: [DYRawImage]?
    let sticker: DYRawSticker?
    let reply_id: DYFlexID?
    let reply_to_reply_id: DYFlexID?
    let reply_comment: [DYRawComment]?

    private static func pick(_ o: DYRawURL?) -> (u: String, w: Double, h: Double)? {
        guard let u = o?.url_list?.first, !u.isEmpty else { return nil }
        return (u, o?.width ?? 0, o?.height ?? 0)
    }

    func model(topLevel: Bool) -> DYComment {
        let images: [DYCommentImage] = (image_list ?? []).compactMap { x in
            guard let m = Self.pick(x.medium_url) ?? Self.pick(x.thumb_url) ?? Self.pick(x.crop_url) ?? Self.pick(x.origin_url) else { return nil }
            let o = Self.pick(x.origin_url) ?? m
            return DYCommentImage(thumb: m.u, full: o.u, w: o.w > 0 ? o.w : m.w, h: o.h > 0 ? o.h : m.h)
        }
        var stk: DYCommentImage?
        if let s = sticker, let st = Self.pick(s.static_url) ?? Self.pick(s.animate_url) {
            let an = Self.pick(s.animate_url) ?? st
            stk = DYCommentImage(thumb: st.u, full: an.u, w: s.width ?? st.w, h: s.height ?? st.h)
        }
        return DYComment(id: cid?.value ?? "", text: text ?? "", name: user?.nickname ?? "",
                         avatar: user?.avatar_thumb?.url_list?.first, digg: digg_count ?? 0,
                         time: create_time ?? 0, replies: topLevel ? (reply_comment_total ?? 0) : 0, ip: ip_label,
                         sec: user?.sec_uid, userDigged: user_digged ?? 0, images: images, sticker: stk,
                         pinned: nil, parent: reply_id?.value, uid: user?.uid?.value, replyTo: reply_to_reply_id?.value)
    }
}

extension DYNative {

    @MainActor
    static func comments(_ awemeID: String, cursor: Int, insert: String?) async -> (items: [DYComment], cursor: Int, hasMore: Bool, total: Int)? {
        var extra: [(String, String)] = [("aweme_id", awemeID), ("cursor", String(cursor)), ("count", "20"), ("item_type", "0"),
                                         ("whale_cut_token", ""), ("cut_version", "1"), ("rcFT", "")]
        if let insert, !insert.isEmpty { extra.append(("insert_ids", insert)) }
        do {
            let r = try await get("/aweme/v1/web/comment/list/", extra, referer: host + "/video/" + awemeID)
            guard r.status == 200, !r.data.isEmpty, let p = try? JSONDecoder().decode(DYRawCommentPage.self, from: r.data),
                  (p.status_code ?? 0) == 0 else {
                DYLiveModel.log("DDNATIVE comment fail http=\(r.status) bytes=\(r.data.count) ms=\(r.ms)")
                return nil
            }
            let ins = !(insert ?? "").isEmpty
            let items = (p.comments ?? []).map { c -> DYComment in
                var m = c.model(topLevel: true)
                if ins, let rc = c.reply_comment, !rc.isEmpty { m.pinned = rc.map { $0.model(topLevel: false) } }
                return m
            }
            DYLiveModel.log("DDNATIVE comment ok n=\(items.count) ms=\(r.ms)")
            return (items, p.cursor ?? 0, (p.has_more ?? 0) != 0, p.total ?? 0)
        } catch {
            DYLiveModel.log("DDNATIVE comment error \((error as NSError).code)")
            return nil
        }
    }


    @MainActor
    static func replies(_ awemeID: String, commentID: String, cursor: Int) async -> (items: [DYComment], cursor: Int, hasMore: Bool)? {
        let extra: [(String, String)] = [("item_id", awemeID), ("comment_id", commentID), ("cut_version", "1"),
                                         ("cursor", String(cursor)), ("count", "10"), ("item_type", "0")]
        for path in ["/aweme/v2/web/comment/list/reply/", "/aweme/v1/web/comment/list/reply/"] {
            guard let r = try? await get(path, extra, referer: host + "/video/" + awemeID), r.status == 200, !r.data.isEmpty,
                  let p = try? JSONDecoder().decode(DYRawCommentPage.self, from: r.data), (p.status_code ?? 0) == 0,
                  p.comments != nil else { continue }
            let items = (p.comments ?? []).map { $0.model(topLevel: false) }
            DYLiveModel.log("DDNATIVE reply ok n=\(items.count) ms=\(r.ms)")
            return (items, p.cursor ?? 0, (p.has_more ?? 0) != 0)
        }
        DYLiveModel.log("DDNATIVE reply fail")
        return nil
    }
}
