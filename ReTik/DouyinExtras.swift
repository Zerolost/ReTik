

import SwiftUI
import Combine
import AVFoundation
import Photos



extension DYAweme.Author: Identifiable { public var id: String { secUid ?? name } }

struct DYDanmaku: Identifiable, Decodable, Equatable {
    let id: String
    let text: String
    let offset: Double
}
extension DYDanmaku {

    static func merged(_ a: [DYDanmaku], _ b: [DYDanmaku]) -> [DYDanmaku] {
        var seen = Set<String>()
        var out: [DYDanmaku] = []
        for d in a + b where seen.insert(d.id).inserted { out.append(d) }
        return out.sorted { $0.offset < $1.offset }
    }
}


struct DYUser: Decodable, Equatable {
    let name: String
    let avatar: String?
    let signature: String
    let secUid: String
    let uid: String
    let followers: Int
    let following: Int
    let likes: Int
    let works: Int
    let ip: String?

    let cover: String?
}


struct DYEmoji: Codable, Identifiable, Hashable {
    var id: String { displayName }
    let displayName: String
    let url: String?
}
private struct DYEmojiResp: Decodable { let status: Int; let items: [DYEmoji] }


struct DYFriend: Codable, Identifiable, Hashable {
    var id: String { secUid.isEmpty ? name : secUid }
    let name: String
    let avatar: String?
    let secUid: String
}
private struct DYFriendPage: Decodable { let status: Int; let items: [DYFriend]; let cursor: String; let hasMore: Bool }


struct DYHot: Identifiable, Decodable, Equatable {
    var id: String { "\(pos ?? 0):\(word)" }
    let word: String
    let hot: Int
    let pos: Int?
}

struct DYSug: Identifiable, Decodable, Equatable {
    var id: String { word }
    let word: String
}


enum DYCollectSub: String, CaseIterable, Identifiable {
    case folders, video, music, mix, series
    var id: String { rawValue }
    var title: String {
        switch self {
        case .folders: "我的收藏夹"
        case .video: "视频"
        case .music: "音乐"
        case .mix: "合集"
        case .series: "短剧"
        }
    }
}

enum DYListKind: String, CaseIterable, Identifiable {

    case post, secret, like, collect, history, later
    var id: String { rawValue }

    var supportsBatch: Bool { self == .post || self == .secret || self == .like || self == .collect }

    var isWorks: Bool { self == .post || self == .secret }
    var title: String {
        switch self {
        case .post: "作品"
        case .secret: "私密作品"
        case .like: "喜欢"
        case .collect: "收藏"
        case .history: "历史"
        case .later: "稍后再看"
        }
    }
}

private struct DYListPage: Decodable { let status: Int; let items: [DYAweme]; let cursor: String; let hasMore: Bool; let code: Int?; let msg: String? }
private struct DYDanmakuPage: Decodable { let status: Int; let items: [DYDanmaku] }

private struct DYReplyPage: Decodable { let status: Int; let items: [DYComment]; let cursor: Int; let hasMore: Bool; let msg: String? }

@MainActor final class DYOnceFlag { var done = false; init() {} }

private struct DYPublishResp: Decodable { let status: Int; let code: Int?; let msg: String?; let comment: DYComment?; let danmakuID: String?; let diagnostic: String?; var verify: String? = nil }
private struct DYUserResp: Decodable { let status: Int; let user: DYUser?; let msg: String?; var code: Int? = nil }
private struct DYSugResp: Decodable { let status: Int; let items: [DYSug] }



extension DouyinBridge {

    private func list(_ js: String, _ args: [String: Any]) async throws -> (items: [DYAweme], cursor: String, hasMore: Bool) {
        let d: Data
        if js == Self.searchJS {
            let key = "video|\(args["kw"] ?? "")|\(args["cursor"] ?? "")"
            d = try await DYSearchGate.fetch(key: key) { [self] in try await self.call(js, args: args) }
        } else {
            d = try await call(js, args: args)
        }
        let p = try JSONDecoder().decode(DYListPage.self, from: d)
        if p.code == 8 || p.code == 2483 || (p.msg ?? "").contains("未登录") || (p.msg ?? "").contains("请先登录") {
            throw DYError.bad("抖音未登录：请在「我的」中登录后重试")
        }
        if js == Self.searchJS, p.status < 0 {
            throw DYError.bad(p.status == -2 || p.status == -3 ? "搜索请求超时，请稍后重试" : "搜索连接失败，请稍后重试")
        }
        guard p.status == 200 else { throw DYError.blocked("HTTP \(p.status)") }
        if js == Self.searchJS, let m = p.msg, m.hasPrefix("DIAG ") { DYLiveModel.log("DDSEARCH tab=video empty \(m)") }
        if js == Self.searchJS, let code = p.code, code != 0 {
            let message = p.msg.flatMap { $0.isEmpty ? nil : $0 } ?? "搜索暂不可用（\(code)）"
            throw DYError.bad(message)
        }
        return (p.items, p.cursor, p.hasMore)
    }

    func selfSecUid() async throws -> String {
        if let s = selfSecCache { return s }
        let u = try await selfProfile()
        selfSecCache = u.secUid
        return u.secUid
    }

    func selfProfile() async throws -> DYUser {
        let d = try await call(Self.selfJS, args: [:])
        let r = try JSONDecoder().decode(DYUserResp.self, from: d)
        if let u = r.user, !u.secUid.isEmpty { return u }


        if r.status < 0 { throw DYError.bad("读取账号资料超时或网络不通，请稍后重试") }
        guard r.status == 200 else { throw DYError.blocked("HTTP \(r.status)") }

        if let m = r.msg, !m.isEmpty { throw DYError.bad(m) }
        if r.code == 8 { throw DYError.bad("抖音未登录") }
        throw DYError.blocked(r.code.map { "资料接口 code=\($0)" } ?? "资料接口返回为空")
    }

    func userProfile(_ sec: String) async throws -> DYUser {
        let d = try await call(Self.otherJS, args: ["sec": sec])
        let r = try JSONDecoder().decode(DYUserResp.self, from: d)
        guard let u = r.user else { throw DYError.bad(r.msg ?? "读取作者信息失败") }
        return u
    }

    func myList(_ kind: DYListKind, cursor: String) async throws -> (items: [DYAweme], cursor: String, hasMore: Bool) {
        switch kind {
        case .post:
            let sec = try await selfSecUid()

            var cur = cursor
            for _ in 0..<5 {
                let r = try await list(Self.postJS, ["sec": sec, "cursor": cur])
                if !r.items.isEmpty || !r.hasMore || r.cursor == cur { return r }
                cur = r.cursor
            }
            return try await list(Self.postJS, ["sec": sec, "cursor": cur])
        case .secret:
            _ = try await selfSecUid()
            return try await list(Self.privateJS, ["cursor": cursor])
        case .like:
            let sec = try await selfSecUid()
            return try await list(Self.likeJS, ["sec": sec, "cursor": cursor])
        case .collect: return try await list(Self.collectJS, ["cursor": cursor])
        case .history: return try await list(Self.historyJS, ["cursor": cursor])
        case .later: return try await list(Self.laterJS, ["cursor": cursor])
        }
    }

    func followFeed(cursor: String) async throws -> (items: [DYAweme], cursor: String, hasMore: Bool) {


        if cursor == "0" { _ = try await selfProfile() }
        let r = try await list(Self.followJS, ["cursor": cursor])
        #if DEBUG
        if cursor == "0" {
            let me = try? await selfProfile()
            let who = me.map { "\($0.name)(关注\($0.following)/粉丝\($0.followers))" } ?? "未登录"
            let names = r.items.prefix(6).map { "\($0.author.name)[f\($0.author.follow ?? -1)]" }.joined(separator: " | ")
            DYLiveModel.log("DDFOLLOW me=\(who) n=\(r.items.count) more=\(r.hasMore) cur=\(r.cursor) first=\(names)")
        }
        #endif
        return r
    }


    func emojiList() async -> [DYEmoji] {
        guard let d = try? await call(Self.emojiJS, args: [:], attempts: 2),
              let r = try? JSONDecoder().decode(DYEmojiResp.self, from: d) else { return [] }
        let items = r.items.filter { !$0.displayName.isEmpty }
        #if DEBUG
        DYLiveModel.log("DDEMOJI status=\(r.status) n=\(items.count) hasUrl=\(items.filter { $0.url != nil }.count)")
        #endif
        return items
    }


    func followingUsers(cursor: String = "0") async throws -> (items: [DYFriend], cursor: String, hasMore: Bool) {
        let d = try await call(Self.atListJS, args: ["cursor": cursor], attempts: 2)
        let p = try JSONDecoder().decode(DYFriendPage.self, from: d)

        DYLiveModel.log("DDFOLLOWING status=\(p.status) n=\(p.items.count) more=\(p.hasMore)")
        if p.status != 200 { throw DYError.blocked("HTTP \(p.status)") }
        return (p.items, p.cursor, p.hasMore)
    }


    func search(_ kw: String, offset: String) async throws -> (items: [DYAweme], cursor: String, hasMore: Bool) {
        let r = try await list(Self.searchJS, ["kw": kw, "cursor": offset])
        DYLiveModel.log("DDSEARCH tab=video off=\(offset.split(separator: "|").first ?? "") sid=\(offset.contains("|") ? 1 : 0) n=\(r.items.count) more=\(r.hasMore)")
        return r
    }


    func hotSearch() async -> [DYHot] {
        guard let d = try? await call(Self.hotJS, args: [:], attempts: 1) else { return [] }
        return (try? JSONDecoder().decode([DYHot].self, from: d)) ?? []
    }

    func suggest(_ kw: String) async -> [DYSug] {
        guard let d = try? await call(Self.sugJS, args: ["kw": kw], attempts: 1),
              let r = try? JSONDecoder().decode(DYSugResp.self, from: d) else { return [] }
        return r.items
    }

    func danmaku(_ id: String, durationMs: Int) async throws -> [DYDanmaku] {
        let d = try await call(Self.danmakuJS, args: ["id": id, "dur": String(max(durationMs, 15000))], attempts: 1)
        let r = try JSONDecoder().decode(DYDanmakuPage.self, from: d)
        return r.items.sorted { $0.offset < $1.offset }
    }


    func danmakuWindow(_ id: String, startMs: Int, endMs: Int, durationMs: Int) async throws -> [DYDanmaku] {
        let d = try await call(Self.danmakuWindowJS,
                               args: ["id": id, "from": String(startMs), "to": String(endMs), "dur": String(durationMs)],
                               attempts: 1)
        let r = try JSONDecoder().decode(DYDanmakuPage.self, from: d)
        return r.items.sorted { $0.offset < $1.offset }
    }




    func danmakuStream(_ id: String, durationMs: Int) -> AsyncStream<[DYDanmaku]> {
        AsyncStream { continuation in
            let task = Task {
                let total = max(durationMs, 15_000)
                let windowMs = 30_000
                var seen = Set<String>()
                var startMs = 0
                var rounds = 0
                while startMs < total, rounds < 40 {
                    if Task.isCancelled { break }
                    let endMs = min(startMs + windowMs, total)
                    do {
                        let chunk = try await self.danmakuWindow(id, startMs: startMs, endMs: endMs, durationMs: total)
                        let fresh = chunk.filter { seen.insert($0.id).inserted }
                        if !fresh.isEmpty { continuation.yield(fresh) }
                        if chunk.isEmpty {
                            startMs = endMs
                        } else {
                            let maxMs = Int((chunk.map(\.offset).max() ?? 0) * 1000)

                            startMs = max(startMs + 5_000, min(endMs, maxMs + 500))
                        }
                    } catch {
                        break
                    }
                    rounds += 1

                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }




    func fetchReplies(_ id: String, commentID: String, cursor: Int) async throws -> (items: [DYComment], cursor: Int, hasMore: Bool) {
        if DYNative.enabled, let p = await DYNative.replies(id, commentID: commentID, cursor: cursor) { return p }
        if DYNative.nativeOnly { throw DYError.bad("原生接口失败：回复") }
        let d = try await call(Self.replyJS, args: ["id": id, "cid": commentID, "cursor": String(cursor)], attempts: 1)
        let p = try JSONDecoder().decode(DYReplyPage.self, from: d)
        guard p.status == 200 else { throw DYError.blocked(p.msg ?? "HTTP \(p.status)") }
        return (p.items, p.cursor, p.hasMore)
    }




    func publishComment(_ awemeID: String, text: String, replyID: String? = nil, replyToReplyID: String? = nil,
                        image: DYImageXUploadResult? = nil) async throws -> DYComment {
        let args: [String: Any] = ["id": awemeID, "text": text, "reply": replyID ?? "0", "replyTo": replyToReplyID ?? "0",
                                   "imgUri": image?.uri ?? "", "imgW": String(image?.width ?? 0),
                                   "imgH": String(image?.height ?? 0), "imgFmt": image?.format ?? ""]
        let operationID = UUID().uuidString
        DYLiveModel.log("DDSEND comment op=\(operationID) phase=prepare")


        if image == nil, DYNative.enabled, DYNative.writeEnabled {
            let identity = try? await selfProfile()
            let t0 = Date().timeIntervalSince1970
            switch await DYNative.publishComment(awemeID, text: text, replyID: replyID, replyToReplyID: replyToReplyID,
                                                 ticketWeb: web, op: operationID) {
            case .sent(let c):
                DYLiveModel.log("DDSEND comment op=\(operationID) phase=acknowledged via=native")
                return c
            case .rejected(let code, let msg):
                DYLiveModel.log("DDSEND comment op=\(operationID) phase=rejected via=native code=\(code)")
                if code == 8 { throw DYLoginExpired() }
                throw DYError.bad(msg?.isEmpty == false ? msg! : "评论被拒绝（\(code)），草稿已保留")
            case .unknown:
                DYLiveModel.log("DDSEND comment op=\(operationID) phase=reconcile via=native")
                if let mine = await Self.firstWithin(Self.reconcileTimeout, { [weak self] in
                    await self?.findMySentComment(awemeID, text: text, replyID: replyID, replyToReplyID: replyToReplyID,
                                                  imageSentAt: t0, identity: identity, hasImage: false)
                }) {
                    DYLiveModel.log("DDSEND comment op=\(operationID) phase=verified via=native")
                    return mine
                }
                throw DYCommentUnconfirmed(message: "结果未确认，可能已发出；先刷新评论区核对")
            case .needsVerify(let decision):

                DYLiveModel.log("DDSEND comment op=\(operationID) phase=verify-required via=native")
                if let mine = await Self.firstWithin(Self.reconcileTimeout, { [weak self] in
                    await self?.findMySentComment(awemeID, text: text, replyID: replyID, replyToReplyID: replyToReplyID,
                                                  imageSentAt: t0, identity: identity, hasImage: false)
                }) {
                    DYLiveModel.log("DDSEND comment op=\(operationID) phase=verified via=native")
                    return mine
                }
                switch await DYPassportVerify.run(decision: decision) {
                case .passed:
                    switch await DYNative.publishComment(awemeID, text: text, replyID: replyID, replyToReplyID: replyToReplyID,
                                                         ticketWeb: web, op: operationID) {
                    case .sent(let c):
                        DYLiveModel.log("DDSEND comment op=\(operationID) phase=acknowledged via=native-after-verify")
                        return c
                    case .rejected(let code, let msg):
                        if code == 8 { throw DYLoginExpired() }
                        throw DYError.bad(msg?.isEmpty == false ? msg! : "评论被拒绝（\(code)），草稿已保留")
                    case .needsVerify:
                        DYLiveModel.log("DDSEND comment op=\(operationID) phase=verify-again via=native")
                        throw DYError.bad("验证通过了，但抖音仍要求验证，这条没发出去；草稿已保留，稍后再试")
                    case .unknown, .notSent:
                        throw DYCommentUnconfirmed(message: "结果未确认，可能已发出；先刷新评论区核对")
                    }
                case .cancelled:
                    throw DYError.bad("已取消身份验证，这条没发出去；草稿已保留")
                case .failed(let why):
                    throw DYError.bad("身份验证没完成（\(why)），这条没发出去；草稿已保留")
                }
            case .notSent(let why):
                if DYNative.nativeOnly {
                    DYLiveModel.log("DDSEND comment op=\(operationID) phase=native-not-sent native-only")
                    throw DYError.bad("原生发评论没发出（\(why)），草稿已保留")
                }
                DYLiveModel.log("DDSEND comment op=\(operationID) phase=native-fallback-web")
            }
        }
        guard await ensureWriteReady() else {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=not-ready")
            throw DYError.bad("评论签名页尚未就绪，未发送；草稿已保留")
        }

        let identity = try? await selfProfile()
        do {
            return try await publishViaAPI(awemeID, text: text, replyID: replyID, replyToReplyID: replyToReplyID,
                                           image: image, args: args, identity: identity, operationID: operationID, phase: "submit")
        } catch let v as DYCommentNeedsVerify {

            DYLiveModel.log("DDSEND comment op=\(operationID) phase=verify-required")
            switch await DYPassportVerify.run(decision: v.decision) {
            case .passed:
                do {
                    return try await publishViaAPI(awemeID, text: text, replyID: replyID, replyToReplyID: replyToReplyID,
                                                   image: image, args: args, identity: identity, operationID: operationID, phase: "resubmit")
                } catch is DYCommentNeedsVerify {
                    DYLiveModel.log("DDSEND comment op=\(operationID) phase=verify-again")
                    throw DYError.bad("验证通过了，但抖音仍要求验证，这条没发出去；草稿已保留，稍后再试")
                }
            case .cancelled:
                throw DYError.bad("已取消身份验证，这条没发出去；草稿已保留")
            case .failed(let why):
                throw DYError.bad("身份验证没完成（\(why)），这条没发出去；草稿已保留")
            }
        }
    }


    private func publishViaAPI(_ awemeID: String, text: String, replyID: String?, replyToReplyID: String?, image: DYImageXUploadResult?,
                               args: [String: Any], identity: DYUser?, operationID: String, phase: String) async throws -> DYComment {
        let sentAt = Date().timeIntervalSince1970
        DYLiveModel.log("DDSEND comment op=\(operationID) phase=\(phase)")
        let d: Data
        do { d = try await call(Self.publishJS, args: args, attempts: 1) }
        catch {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=transport-unknown")
            throw DYCommentUnconfirmed(message: "结果未确认，可能已发出；先刷新评论区核对")
        }
        guard let r = try? JSONDecoder().decode(DYPublishResp.self, from: d) else {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=decode-unknown")
            throw DYCommentUnconfirmed(message: "回执无法识别，可能已发出；先刷新评论区核对")
        }

        DYLiveModel.log("DDSEND comment op=\(operationID) phase=response status=\(r.status) code=\(r.code.map(String.init) ?? "nil") diag=\(r.diagnostic ?? "-")")
        if r.status == -4 {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=not-ready-js")
            throw DYError.bad("评论签名页尚未就绪，未发送；草稿已保留")
        }
        if r.code == 8 {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=verification-required")
            throw DYLoginExpired()
        }
        if r.status == 200, r.code == 0, let c = r.comment, Self.isServerCommentID(c.id) {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=acknowledged")
            return c
        }

        if let code = r.code, code != 0 {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=rejected")
            throw DYError.bad(r.msg?.isEmpty == false ? r.msg! : "评论被拒绝（\(code)），草稿已保留")
        }

        DYLiveModel.log("DDSEND comment op=\(operationID) phase=reconcile")
        let started = Date()
        let mine = await Self.firstWithin(Self.reconcileTimeout) { [weak self] in
            await self?.findMySentComment(awemeID, text: text, replyID: replyID,
                                          replyToReplyID: replyToReplyID, imageSentAt: sentAt,
                                          identity: identity, hasImage: image != nil)
        }
        if let mine {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=verified")
            return mine
        }
        let waited = Int(Date().timeIntervalSince(started) * 1000)

        if let decision = r.verify, !decision.isEmpty, r.comment == nil {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=needs-verify waitedMs=\(waited)")
            throw DYCommentNeedsVerify(decision: decision)
        }

        if r.status == 403 {
            DYLiveModel.log("DDSEND comment op=\(operationID) phase=blocked-403 waitedMs=\(waited)")
            throw DYLoginExpired()
        }
        DYLiveModel.log("DDSEND comment op=\(operationID) phase=unknown waitedMs=\(waited)")
        throw DYCommentUnconfirmed(message: "结果未确认，可能已发出；先刷新评论区核对")
    }


    static var reconcileTimeout: Double = 8


    static func firstWithin<T>(_ seconds: Double, _ work: @escaping @MainActor () async -> T?) async -> T? {
        let once = DYOnceFlag()
        return await withCheckedContinuation { (cont: CheckedContinuation<T?, Never>) in
            Task { @MainActor in
                let v = await work()
                if !once.done { once.done = true; cont.resume(returning: v) }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                if !once.done { once.done = true; cont.resume(returning: nil) }
            }
        }
    }

    private static func isServerCommentID(_ id: String) -> Bool {
        !id.isEmpty && id != "0" && id.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }



    private func findMySentComment(_ awemeID: String, text: String, replyID: String?, replyToReplyID: String?,
                                   imageSentAt sentAt: Double, identity: DYUser?, hasImage: Bool) async -> DYComment? {
        guard !text.isEmpty, let me = identity, !me.secUid.isEmpty || !me.uid.isEmpty else { return nil }
        let parent = replyID.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        let target = replyToReplyID.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
        let items: [DYComment]
        if let parent {
            guard let page = try? await fetchReplies(awemeID, commentID: parent, cursor: 0) else { return nil }
            items = page.items
        } else {
            guard target == nil, let page = try? await fetchComments(awemeID, cursor: 0) else { return nil }
            items = page.items
        }
        let now = Date().timeIntervalSince1970
        let matches = items.filter { c in

            let secMatches = !me.secUid.isEmpty && c.sec?.isEmpty == false && c.sec == me.secUid
            let uidMatches = !me.uid.isEmpty && c.uid?.isEmpty == false && c.uid == me.uid
            if !me.secUid.isEmpty, let sec = c.sec, !sec.isEmpty, sec != me.secUid { return false }
            if !me.uid.isEmpty, let uid = c.uid, !uid.isEmpty, uid != me.uid { return false }

            guard secMatches || uidMatches, Self.isServerCommentID(c.id), c.text == text,
                  c.time >= sentAt, c.time <= now,
                  !hasImage || !(c.images ?? []).isEmpty else { return false }
            let actualParent = c.parent.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            let actualTarget = c.replyTo.flatMap { $0.isEmpty || $0 == "0" ? nil : $0 }
            return actualParent == parent && actualTarget == target
        }
        return matches.count == 1 ? matches.first : nil
    }


    func replyIsVisible(_ awemeID: String, thread: String, id: String) async -> Bool? {
        var cursor = 0
        for attempt in 0..<2 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(2)); cursor = 0 }
            for _ in 0..<3 {
                guard let page = try? await fetchReplies(awemeID, commentID: thread, cursor: cursor) else { return nil }
                if page.items.contains(where: { $0.id == id }) { return true }
                guard page.hasMore, !page.items.isEmpty else { break }
                cursor = page.cursor
            }
        }
        return false
    }


    func deleteComment(_ cid: String) async throws -> DYActionResult {
        await ensureWriteReady()
        let d = try await call(Self.deleteCommentJS, args: ["cid": cid], attempts: 1)
        let r = try JSONDecoder().decode(DYPublishResp.self, from: d)
        DYLiveModel.log("DDSEND comment-delete status=\(r.status) code=\(r.code.map(String.init) ?? "nil") msg=\(r.msg ?? "-")")
        return Self.manageResult(DYManageResp(status: r.status, statusCode: r.code, msg: r.msg))
    }


    func postDanmaku(_ awemeID: String, text: String, offset: Double) async throws -> String {
        let d = try await call(Self.danmakuPostJS, args: ["id": awemeID, "text": text, "offset": String(Int(max(0, offset) * 1000))], attempts: 1)
        let r = try JSONDecoder().decode(DYPublishResp.self, from: d)
        DYLiveModel.log("DDSEND danmaku status=\(r.status) code=\(r.code ?? -1) msg=\(r.msg ?? "-") id=\(r.danmakuID ?? "-")")
        if r.code == 8 { throw DYError.bad("抖音未登录") }
        guard r.status == 200, (r.code ?? 0) == 0 else {
            throw DYError.bad(r.msg?.isEmpty == false ? r.msg! : "发送失败（HTTP \(r.status) / \(r.code ?? -1)）")
        }
        return r.danmakuID ?? UUID().uuidString
    }

    func deleteDanmaku(_ id: String) async -> Bool {
        guard let d = try? await call(Self.danmakuDeleteJS, args: ["did": id], attempts: 1),
              let r = try? JSONDecoder().decode(DYPublishResp.self, from: d) else { return false }
        return r.status == 200 && (r.code ?? 0) == 0
    }

    private static let cmap = #"""
    const cmapImg = o => { const u = o && o.url_list && o.url_list[0]; return u ? { u, w: o.width || 0, h: o.height || 0 } : null; };
    const cmapImages = c => (c.image_list || []).map(x => {
      const m = cmapImg(x.medium_url) || cmapImg(x.thumb_url) || cmapImg(x.crop_url) || cmapImg(x.origin_url);
      const o = cmapImg(x.origin_url) || m;
      return m ? { thumb: m.u, full: o.u, w: o.w || m.w, h: o.h || m.h } : null;
    }).filter(Boolean);
    const cmap = c => c ? ({ id: typeof c.cid === 'string' ? c.cid : Number.isSafeInteger(c.cid) ? String(c.cid) : '', text: c.text || '', name: (c.user && c.user.nickname) || '', sec: (c.user && c.user.sec_uid) || null, avatar: c.user && first(c.user.avatar_thumb),
      digg: c.digg_count || 0, time: c.create_time || Math.floor(Date.now() / 1000), replies: 0, ip: c.ip_label || null,
      images: cmapImages(c) }) : null;
    """#


    #if DEBUG
    static var capturePublishJS: String { publishJS }
    #endif
    static let publishJS = cmap + #"""

    const ck = n => { const c = (typeof document !== 'undefined' && document.cookie) || ''; const m = c.match(new RegExp('(?:^|;\\s*)' + n + '=([^;]*)')); return m ? decodeURIComponent(m[1]) : ''; };
    const fp = ck('s_v_web_id') || ck('verifyFp');
    const ident = { msToken: ck('msToken'), webid: ck('webid'), verifyFp: fp, fp: fp };
    const haveIdent = Object.keys(ident).filter(k => ident[k]).join(',');
    const P = q(Object.assign({ app_name: 'aweme', enter_from: 'video_detail', previous_page: 'video_detail' }, ident));
    const body = new URLSearchParams({ aweme_id: id, text: text, text_extra: '[]', comment_send_celltime: '0', comment_video_celltime: '0' });
    if (reply && reply !== '0') { body.set('reply_id', reply); body.set('reply_to_reply_id', (replyTo && replyTo !== '0') ? replyTo : '0'); }

    const hasImage = typeof imgUri === 'string' && imgUri !== '';
    if (hasImage) {
      body.set('image_uri_list', imgUri); body.set('image_widths', imgW); body.set('image_heights', imgH); body.set('image_formats', imgFmt);
      body.set('paste_edit_method', 'non_paste'); body.set('one_level_comment_rank', '-1');
    }

    const sdk = typeof sdkReady === 'function' ? await sdkReady(6000) : false;
    if (!sdk) return JSON.stringify({ status: -4, code: null, msg: '评论签名页尚未就绪，未发送；草稿已保留', comment: null, danmakuID: null, diagnostic: 'sdk=false phase=not-ready' });
    const r = await req('POST', '/aweme/v1/web/comment/publish?' + P, body.toString(), { 'x-secsdk-csrf-token': 'DOWNGRADE' });
    const raw = r.t || '', parsed = parse(raw), d = parsed || {};
    const kind = !raw.trim() ? 'empty' : parsed !== null ? 'json' : /^\s*</.test(raw) ? 'html' : 'other';

    const keys = Object.keys(d).filter(k => /^[a-zA-Z_]+$/.test(k)).slice(0, 12).join(',');
    const signed = /a_bogus=/.test(r.u || '');
    const hooked = (f) => { try { return !/native code/.test(f().toString()); } catch (e) { return 'na'; } };
    const diagnostic = 'kind=' + kind + ' chars=' + raw.length + ' keys=' + keys + ' ident=' + (haveIdent || 'none')
      + ' sdk=' + sdk + ' signed=' + signed + ' img=' + hasImage + ' imgBack=' + ((d.comment && d.comment.image_list) || []).length

      + ' req=' + (typeof reply === 'string' && reply ? reply : '0') + '/' + (typeof replyTo === 'string' && replyTo ? replyTo : '0')
      + ' got=' + (d.comment ? String(d.comment.reply_id ?? '-') + '/' + String(d.comment.reply_to_reply_id ?? '-') + ' st=' + String(d.comment.status ?? '-') : '-')

      + (() => { const h = String(r.h || '').toLowerCase(); const f = n => h.includes('\n' + n + ':') ? 1 : 0;
          return ' vp=' + f('x-tt-verify-passport-decision') + ' bt=' + f('bdturing-verify') + ' vc=' + f('x-vc-bdturing-parameters')
            + ' tg=' + f('bd-ticket-guard-result') + ' shark=' + ((d.data && d.data.shark_decision_conf) ? 1 : 0)
            + ' tgr=' + (() => { const m = h.match(/\nbd-ticket-guard-result:\s*([^\r\n]*)/); if (!m) return '-'; const v = m[1].trim(); return /^-?\d{1,6}$/.test(v) ? v : 'x'; })(); })()
      + ' xhrHooked=' + hooked(() => XMLHttpRequest.prototype.send)
      + ' fetchHooked=' + hooked(() => window.fetch);
    const fallback = kind === 'empty' ? '抖音返回空响应，未能确认评论是否发送，请勿连续重发'
      : kind === 'html' ? '抖音返回了网页而非评论结果，请在网页版查看是否有验证提示'
      : '未收到有效的评论确认结果，请勿连续重发';
    const msg = d.status_msg || ((!d.comment || d.status_code !== 0 || r.s !== 200) ? fallback : null);

    const vm = String(r.h || '').match(/\nx-tt-verify-passport-decision:\s*([^\r\n]*)/i);
    const verify = !d.comment && vm && vm[1].trim() ? vm[1].trim() : null;
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg, comment: cmap(d.comment), danmakuID: null, diagnostic, verify });
    """#

    static let deleteCommentJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const r = await req('POST', '/aweme/v1/web/comment/delete?' + q({ cid: cid, channel_id: '0', app_name: 'aweme' }), '');
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || null, comment: null, danmakuID: null });
    """#

    static let danmakuPostJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const r = await req('POST', '/aweme/v1/web/danmaku/post_v2/?' + q({ item_id: id, offset_time: offset, text: text, user_id: '', enter_from: 'video_detail', previous_page: 'video_detail' }), '');
    const d = parse(r.t) || {};
    const dm = d.danmaku || d.data || {};
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || (r.s === 200 ? null : (r.t || '').slice(0, 80)), comment: null,
      danmakuID: dm.danmaku_id ? String(dm.danmaku_id) : (d.danmaku_id ? String(d.danmaku_id) : null) });
    """#

    static let danmakuDeleteJS = #"""
    const r = await req('POST', '/aweme/v1/web/danmaku/delete_v2/?' + q({ app_name: 'aweme', format: 'json', user_type: '1', danmaku_id: did }), '');
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || null, comment: null, danmakuID: null });
    """#



    private static let listTail = #"""
    const pack = (r, d, arr, cur, more) => JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || (r.s === 200 ? null : (r.t || '').slice(0, 80)),
      items: (arr || []).filter(a => a && (a.video || a.images) && !a.is_ads).map(mapA), cursor: String(cur ?? 0), hasMore: !!more });
    """#

    private static let userMap = #"""
    const coverOf = raw => {
      if (!raw) return null;
      const item = Array.isArray(raw) ? raw[0] : raw;
      return first(item);
    };
    const umap = u => u ? ({ name: u.nickname || '', avatar: first(u.avatar_larger) || first(u.avatar_thumb), signature: u.signature || '',
      secUid: u.sec_uid || '', uid: u.uid ? String(u.uid) : '', followers: u.follower_count || u.mplatform_followers_count || 0, following: u.following_count || 0,
      likes: u.total_favorited || 0, works: u.aweme_count || 0, ip: u.ip_location || null,
      cover: coverOf(u.cover_url) || coverOf(u.white_cover_url) }) : null;
    """#

    static let selfJS = userMap + #"""
    const r = await req('GET', '/aweme/v1/web/user/profile/self/?' + q({ publish_video_strategy_type: '2', source: 'channel_pc_web', personal_center_strategy: '1' }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, user: umap(d.user), msg: d.status_msg || null, code: typeof d.status_code === 'number' ? d.status_code : null });
    """#

    static let otherJS = userMap + #"""
    const r = await req('GET', '/aweme/v1/web/user/profile/other/?' + q({ sec_user_id: sec, publish_video_strategy_type: '2', personal_center_strategy: '1' }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, user: umap(d.user), msg: d.status_msg || null });
    """#

    static let postJS = listTail + #"""
    const r = await req('GET', '/aweme/v1/web/aweme/post/?' + qPost({ sec_user_id: sec, max_cursor: cursor, locate_query: 'false', show_live_replay_strategy: '1', need_time_list: '1', time_list_query: '0', whale_cut_token: '', cut_version: '1', count: '18' }));
    const d = parse(r.t) || {};

    (d.aweme_list || []).forEach(a => { if (a) a.__ddSelfList = true; });


    const list = (d.aweme_list || []).filter(a => !(a && a.status && Number(a.status.private_status) === 1));
    return pack(r, d, list, d.max_cursor, d.has_more);
    """#


    static let privateJS = listTail + #"""
    const r = await req('GET', '/aweme/v1/web/private/aweme/?' + qPost({ max_cursor: cursor, min_cursor: '0', count: '18' }));
    const d = parse(r.t) || {};
    (d.aweme_list || []).forEach(a => { if (a) a.__ddSelfList = true; });
    return pack(r, d, d.aweme_list, d.max_cursor, d.has_more);
    """#

    static let likeJS = listTail + #"""
    const r = await req('GET', '/aweme/v1/web/aweme/favorite/?' + q({ sec_user_id: sec, max_cursor: cursor, min_cursor: '0', count: '18', cut_version: '1' }));
    const d = parse(r.t) || {};
    return pack(r, d, d.aweme_list, d.max_cursor, d.has_more);
    """#

    static let collectJS = listTail + #"""
    const r = await req('POST', '/aweme/v1/web/aweme/listcollection/?' + q({ cursor: cursor, count: '18' }), 'count=18&cursor=' + cursor);
    const d = parse(r.t) || {};
    return pack(r, d, d.aweme_list, d.cursor, d.has_more);
    """#

    static let historyJS = listTail + #"""
    const r = await req('GET', '/aweme/v1/web/history/read/?' + q({ max_cursor: cursor, count: '20' }));
    const d = parse(r.t) || {};
    return pack(r, d, d.aweme_list, d.max_cursor, d.has_more);
    """#

    static let laterJS = listTail + #"""
    const r = await req('GET', '/aweme/v1/web/watchlater/list/?' + q({ cursor: cursor, count: '20', offset: cursor }));
    const d = parse(r.t) || {};
    const arr = (d.items || []).map(x => x && (x.aweme || x.aweme_info || x)).filter(Boolean);
    return pack(r, d, arr, (d.offset ?? 0), d.has_more);
    """#

    static let followJS = listTail + #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const r = await req('GET', '/aweme/v1/web/follow/feed/?' + q({ cursor: cursor, level: '1', count: '20', pull_type: cursor === '0' ? '0' : '2' }));
    const d = parse(r.t) || {};
    const arr = (d.data || []).map(x => x && (x.aweme || x.aweme_info)).filter(Boolean);
    return pack(r, d, arr, d.cursor, d.has_more);
    """#

    static let emojiJS = #"""
    const r = await req('GET', '/aweme/v1/web/emoji/list/?' + q({}));
    const d = parse(r.t) || {};
    const arr = (d.emoji_list || []).filter(e => e && e.display_name && !e.hide)
      .map(e => ({ displayName: e.display_name, url: ((e.emoji_url || {}).url_list || [])[0] || null }));
    return JSON.stringify({ status: r.s, items: arr });
    """#

    static let atListJS = #"""
    const r = await req('GET', '/aweme/v1/web/familiar/atlist/?' + q({ count: '20', cursor: cursor, scene: 'comment' }));
    const d = parse(r.t) || {};
    const arr = (d.user_list || []).filter(u => u).map(u => ({
      name: u.nickname || '',
      avatar: first(u.avatar_thumb) || first(u.avatar_168x168) || first(u.avatar_300x300),
      secUid: u.sec_uid || ''
    }));
    return JSON.stringify({ status: r.s, items: arr, cursor: String(d.cursor || 0), hasMore: !!d.has_more });
    """#

    static let followingJS = #"""
    const r = await req('GET', '/aweme/v1/web/user/following/list/?' + q({ sec_user_id: sec, count: '30', cursor: cursor, offset: cursor, source_type: '1' }));
    const d = parse(r.t) || {};
    const arr = (d.followings || []).filter(u => u).map(u => ({ name: u.nickname || '', avatar: first(u.avatar_thumb) || first(u.avatar_medium), secUid: u.sec_uid || '' }));
    return JSON.stringify({ status: r.s, items: arr, cursor: String(d.cursor || 0), hasMore: !!d.has_more });
    """#

    static let searchJS = listTail + #"""

    const [off, sid] = String(cursor || '0').split('|');
    const r = await req('GET', '/aweme/v1/web/search/item/?' + q(Object.assign({ search_channel: 'aweme_video_web', keyword: kw, search_source: 'normal_search',
      query_correct_type: '1', is_filter_search: '0', from_group_id: '', offset: off, count: off === '0' ? '20' : '10',
      need_filter_settings: off === '0' ? '1' : '0', list_type: 'single' }, sid ? { search_id: sid } : {})));
    const d = parse(r.t) || {};
    const arr = (d.data || []).map(x => x && (x.aweme_info || x.aweme)).filter(Boolean);
    const nilT = (d.search_nil_info && (d.search_nil_info.search_nil_type || d.search_nil_info.search_nil_item)) || '';
    if (!arr.length) return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: 'DIAG nil=' + (nilT || '-') + ' len=' + (r.t || '').length + ' keys=' + Object.keys(d).slice(0, 10).join('|'), items: [], cursor: String(cursor), hasMore: false });
    return pack(r, d, arr, String(d.cursor ?? 0) + '|' + (sid || (d.log_pb && d.log_pb.impr_id) || (d.extra && d.extra.logid) || ''), d.has_more);
    """#

    static let hotJS = #"""
    const r = await req('GET', '/aweme/v1/web/hot/search/list/?' + q({ detail_list: '1', source: '6', board_type: '0', board_sub_type: '' }));
    const d = parse(r.t) || {};
    const wl = ((d.data || {}).word_list) || [];
    return JSON.stringify(wl.filter(w => w && w.word).map(w => ({ word: w.word, hot: w.hot_value || 0, pos: w.position ?? null })));
    """#

    static let sugJS = #"""
    const r = await req('GET', '/aweme/v1/web/search/sug/?' + q({ keyword: kw, source: 'aweme_video_web', from_group_id: '' }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, items: (d.sug_list || []).map(s => ({ word: s.content || '' })).filter(s => s.word) });
    """#

    static let danmakuJS = #"""
    const r = await req('GET', '/aweme/v1/web/danmaku/get_v2/?' + q({ app_name: 'aweme', format: 'json', group_id: id, item_id: id, start_time: '0', end_time: dur, duration: dur }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, items: (d.danmaku_list || []).filter(x => x && x.text).map(x => ({ id: String(x.danmaku_id), text: x.text, offset: (x.offset_time || 0) / 1000 })) });
    """#


    static let danmakuWindowJS = #"""
    const r = await req('GET', '/aweme/v1/web/danmaku/get_v2/?' + q({ app_name: 'aweme', format: 'json', group_id: id, item_id: id, start_time: from, end_time: to, duration: dur }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, items: (d.danmaku_list || []).filter(x => x && x.text).map(x => ({ id: String(x.danmaku_id), text: x.text, offset: (x.offset_time || 0) / 1000 })) });
    """#

    static let replyJS = #"""
    let r = await req('GET', '/aweme/v2/web/comment/list/reply/?' + q({ item_id: id, comment_id: cid, cut_version: '1', cursor: cursor, count: '10', item_type: '0' }));
    let d = parse(r.t);
    if (!d || !Array.isArray(d.comments)) {
      r = await req('GET', '/aweme/v1/web/comment/list/reply/?' + q({ item_id: id, comment_id: cid, cut_version: '1', cursor: cursor, count: '10', item_type: '0' }));
      d = parse(r.t);
    }
    if (!d) {
      r = await req('GET', '/aweme/v1/web/comment/list/reply/?' + q({ item_id: id, comment_id: cid, cursor: cursor, count: '10', item_type: '0', whale_cut_token: '', cut_version: '1', rcFT: '' }));
      d = parse(r.t);
    }
    if (!d) return JSON.stringify({ status: r.s === 200 ? 403 : r.s, items: [], cursor: 0, hasMore: false, msg: '抖音没返回回复（网页接口受限）' });
    const ddImg = o => { const u = o && o.url_list && o.url_list[0]; return u ? { u, w: o.width || 0, h: o.height || 0 } : null; };
    const ddImages = c => (c.image_list || []).map(x => {
      const m = ddImg(x.medium_url) || ddImg(x.thumb_url) || ddImg(x.crop_url) || ddImg(x.origin_url);
      const o = ddImg(x.origin_url) || m;
      return m ? { thumb: m.u, full: o.u, w: o.w || m.w, h: o.h || m.h } : null;
    }).filter(Boolean);
    const ddSticker = c => {
      const s = c.sticker; if (!s) return null;
      const st = ddImg(s.static_url) || ddImg(s.animate_url); if (!st) return null;
      const an = ddImg(s.animate_url) || st;
      return { thumb: st.u, full: an.u, w: s.width || st.w, h: s.height || st.h };
    };
    const ddStableID = v => typeof v === 'string' ? (v && v !== '0' ? v : null) : Number.isSafeInteger(v) && v > 0 ? String(v) : null;
    const ddCommentID = c => [c.cid, c.user && c.user.uid, c.reply_id, c.reply_to_reply_id].some(v => typeof v === 'number' && !Number.isSafeInteger(v)) ? '' : ddStableID(c.cid) || '';
    const items = (d.comments || []).map(c => ({
      id: ddCommentID(c), text: c.text || '', name: (c.user && c.user.nickname) || '', sec: (c.user && c.user.sec_uid) || null, avatar: c.user && first(c.user.avatar_thumb),
      digg: c.digg_count || 0, time: c.create_time || 0, replies: 0, ip: c.ip_label || null,
      images: ddImages(c), sticker: ddSticker(c),
      uid: ddStableID(c.user && c.user.uid),
      parent: ddStableID(c.reply_id),
      replyTo: ddStableID(c.reply_to_reply_id) }));
    return JSON.stringify({ status: r.s, items, cursor: d.cursor || 0, hasMore: !!d.has_more, msg: null });
    """#
}


@MainActor enum DDNowPlaying {
    static var id = ""
    static var time: Double = 0

    private static var owner: UUID?
    private static var releasedAt = Date.distantPast

    static func note(_ id: String, _ time: Double, owner: UUID) {
        self.id = id; self.time = time; self.owner = owner
    }


    static func release(_ owner: UUID, whilePlaying: Bool) {
        guard self.owner == owner else { return }
        self.owner = nil
        if whilePlaying { releasedAt = Date() }
    }



    static func handoff(_ id: String, to instance: UUID) -> Double? {
        guard self.id == id, time.isFinite, time > 0 else { return nil }
        let liveElsewhere = owner != nil && owner != instance
        guard liveElsewhere || Date().timeIntervalSince(releasedAt) < 1.5 else { return nil }
        return time
    }
}




enum DYDanmakuPolicy {
    static let laneHeight: CGFloat = 28
    static let gap: CGFloat = 28
    static let densityKey = "douyin_video_danmaku_density_v1"

    static let deduplicate = true

    enum Density: Int, CaseIterable, Identifiable {
        case sparse = 0, standard = 1, dense = 2
        var id: Int { rawValue }
        var title: String {
            switch self { case .sparse: "稀疏"; case .standard: "标准"; case .dense: "密集" }
        }
        var maxLanes: Int {
            switch self { case .sparse: 2; case .standard: 4; case .dense: 6 }
        }
        var maxPerSecond: Int {
            switch self { case .sparse: 1; case .standard: 2; case .dense: 4 }
        }
    }
    struct Region { let top: CGFloat; let bottom: CGFloat; let lanes: Int }
    struct Placed { let d: DYDanmaku; let lane: Int; let width: CGFloat; let dur: Double; let start: Double }

    static func region(height: CGFloat, topInset: CGFloat, density: Density, pickerClearance: CGFloat = 0) -> Region {
        guard height.isFinite, height >= 0, topInset.isFinite else { return Region(top: 0, bottom: 0, lanes: 0) }
        let bottom = height / 3
        let top: CGFloat = max(max(0, topInset) + 64, pickerClearance.isFinite ? pickerClearance : 0)
        let available = max(0, ((bottom - top) / laneHeight).rounded(.down))
        return Region(top: top, bottom: bottom, lanes: Int(min(CGFloat(density.maxLanes), available)))
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "zh_CN"))
            .split(whereSeparator: { $0.isWhitespace }).joined()
    }

    static func layout(_ items: [DYDanmaku], w: CGFloat, lanes: Int, speed: CGFloat,
                       density: Density, deduplicate: Bool) -> [Placed] {
        guard w.isFinite, w > 0, speed.isFinite, speed > 0, lanes > 0 else { return [] }
        let laneCount = min(lanes, density.maxLanes)
        var free = Array(repeating: -Double.infinity, count: laneCount)
        var out: [Placed] = []
        var seenIDs = Set<String>(), lastShown: [String: Double] = [:]


        let maxDelay = 2.5
        let sorted = items.enumerated().filter { $0.element.offset.isFinite && $0.element.offset >= 0 }
            .sorted { $0.element.offset == $1.element.offset ? $0.offset < $1.offset : $0.element.offset < $1.element.offset }
        for entry in sorted {
            let d = entry.element
            let text = normalized(d.text)
            guard !d.id.isEmpty, !text.isEmpty, !seenIDs.contains(d.id) else { continue }
            if deduplicate, let last = lastShown[text], d.offset - last < 10 { continue }
            let width = d.text.unicodeScalars.reduce(CGFloat(6)) { $0 + ($1.value < 0x2E80 ? 9 : 16) }

            var lane = -1
            var start = Double.infinity
            for (i, f) in free.enumerated() {
                let candidate = max(d.offset, f)
                if candidate < start { start = candidate; lane = i }
            }
            guard lane >= 0, start - d.offset <= maxDelay else { continue }
            free[lane] = start + Double((width + gap) / speed)
            out.append(Placed(d: d, lane: lane, width: width, dur: Double((w + width) / speed), start: start))
            seenIDs.insert(d.id); lastShown[text] = d.offset
        }
        return out
    }
}





struct DYDanmakuClock {
    var anchorTime: Double = 0
    var anchorDate = Date()
    var rate: Double = 1
    var playing = false


    var slew: Double = 0

    var settleUntil = Date.distantPast

    var epoch = 0

    func now(_ d: Date) -> Double {
        playing ? anchorTime + d.timeIntervalSince(anchorDate) * rate * (1 + slew) : anchorTime
    }


    mutating func seek(_ t: Double, playing p: Bool, rate r: Double) {
        anchorTime = t; anchorDate = Date(); playing = p; rate = r; slew = 0
        settleUntil = Date().addingTimeInterval(2.5)
        epoch += 1
    }


    mutating func userToggle(_ t: Double, playing p: Bool, rate r: Double) {
        settleUntil = .distantPast
        anchorTime = t; anchorDate = Date(); playing = p; rate = r; slew = 0
    }


    static var errSamples: [Double] = []

    mutating func sync(_ t: Double, playing p: Bool, rate r: Double) {
        let now = Date()
        let predicted = self.now(now)
        let err = t - predicted
        let settling = now < settleUntil
        if p, playing {
            Self.errSamples.append(err)
            if Self.errSamples.count >= 40 {
                let e = Self.errSamples
                let absMax = e.map { abs($0) }.max() ?? 0
                let mean = e.reduce(0, +) / Double(e.count)
                DYLiveModel.log("DDDMCLOCK n=\(e.count) mean=\(String(format: "%+.3f", mean))s maxAbs=\(String(format: "%.3f", absMax))s over50ms=\(e.filter { abs($0) > 0.05 }.count)")
                Self.errSamples.removeAll()
            }
        }

        let pausedBlip = settling && !p && playing
        let stateChanged = !pausedBlip && (p != playing || r != rate)
        let hardLimit = settling ? 1.5 : 0.35
        if stateChanged || !playing || abs(err) > hardLimit {
            anchorTime = t; anchorDate = now; slew = 0
            if !pausedBlip { playing = p }
            rate = r
            return
        }

        anchorTime = predicted; anchorDate = now
        slew = max(-0.08, min(0.08, err / max(rate, 0.25)))
        if settling, abs(err) < 0.1 { settleUntil = .distantPast }
        rate = r
    }
}

@Observable @MainActor
final class DYDanmakuClockStore {
    var clock = DYDanmakuClock()

    var snapshot: DYDanmakuClock { clock }

    func sync(_ t: Double, playing p: Bool, rate r: Double) {
        clock.sync(t, playing: p, rate: r)
    }

    func seek(_ t: Double, playing p: Bool, rate r: Double) {
        clock.seek(t, playing: p, rate: r)
    }

    func userToggle(_ t: Double, playing p: Bool, rate r: Double) {
        clock.userToggle(t, playing: p, rate: r)
    }
}





extension EnvironmentValues {
    @Entry var dyDanmakuPickerBottom: CGFloat? = nil
}

struct DYDanmakuLayer: View {
    @Environment(\.dyDanmakuPickerBottom) private var pickerBottom: CGFloat?
    let items: [DYDanmaku]
    let clockStore: DYDanmakuClockStore
    let topInset: CGFloat
    @AppStorage(DYDanmakuPolicy.densityKey) private var densityRaw = DYDanmakuPolicy.Density.standard.rawValue
    private let deduplicate = DYDanmakuPolicy.deduplicate
    private static let stressItems = (0..<600).map {
        DYDanmaku(id: "stress-\($0)", text: "弹幕流畅度测试 \($0)", offset: Double($0) * 0.15)
    }

    private var renderItems: [DYDanmaku] {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_DM_STRESS"] == "1" { return Self.stressItems }
        #endif
        return items
    }

    var body: some View {
        GeometryReader { g in
            let density = DYDanmakuPolicy.Density(rawValue: densityRaw) ?? .standard
            let pickerClearance: CGFloat = pickerBottom.map { $0 - g.frame(in: .global).minY + 8 } ?? 0
            let region: DYDanmakuPolicy.Region = DYDanmakuPolicy.region(
                height: g.size.height, topInset: topInset, density: density, pickerClearance: pickerClearance)

            let lanes = min(density.maxLanes, Int(max(0, (region.bottom - region.top) / DYDanmakuStyle.laneHeight)))
            DYDanmakuLiveSurface(items: renderItems, clock: clockStore.snapshot, regionTop: region.top,
                                 regionHeight: max(0, region.bottom - region.top), lanes: lanes,
                                 density: density, deduplicate: deduplicate)
                .frame(width: g.size.width, height: g.size.height)
        }
        .allowsHitTesting(false)
    }
}




enum DYSaver {
    enum SaveError: LocalizedError {
        case denied, noURL
        var errorDescription: String? {
            switch self {
            case .denied: "没有相册权限：设置 → ReTik → 照片 → 允许添加"
            case .noURL: "这条没有可下载的地址"
            }
        }
    }

    static func save(_ a: DYAweme, fromOfflineLibrary: Bool = false) async throws {
        let st = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard st == .authorized || st == .limited else { throw SaveError.denied }
        if fromOfflineLibrary {
            guard let file = DYOfflineVideoStore.localURL(a.id) else { throw SaveError.noURL }
            try await saveVideo(file)
            return
        }
        if !a.images.isEmpty {
            var datas: [Data] = []
            for s in a.images { if let u = URL(string: s) { datas.append(try await download(u)) } }
            try await PHPhotoLibrary.shared().performChanges {
                for d in datas { PHAssetCreationRequest.forAsset().addResource(with: .photo, data: d, options: nil) }
            }
            return
        }
        guard let s = a.play, let u = URL(string: s) else { throw SaveError.noURL }
        let data = try await download(u)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dd-\(a.id).mp4")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try await saveVideo(file)
    }

    private static func saveVideo(_ file: URL) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: nil)
        }
    }

    private static func download(_ u: URL) async throws -> Data {
        var r = URLRequest(url: u)
        DYMedia.headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
        let (d, resp) = try await URLSession.shared.data(for: r)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw DYError.bad("下载失败 HTTP \(h.statusCode)") }
        return d
    }
}




private struct DYOptionalRefresh: ViewModifier {
    let action: (() async -> Void)?
    func body(content: Content) -> some View {
        if let action { content.refreshable { await action() } } else { content }
    }
}

struct DYGrid: View {
    let items: [DYAweme]
    let hasMore: Bool
    let loading: Bool
    let error: String?
    let onLoadMore: () -> Void
    let onOpen: (Int) -> Void
    var showsPlayCount = false

    var removeTitle: String? = nil
    var onRemove: ((DYAweme) -> Void)? = nil

    var focusID: String? = nil

    var onRefresh: (() async -> Void)? = nil

    var selection: Binding<Set<String>>? = nil

    var loadOnlyOnUserScroll = false
    private let cols = [GridItem(.adaptive(minimum: 140), spacing: 2)]
    @State private var focusVisible = false
    @State private var userScrolled = false

    @ViewBuilder
    private func gridButton(_ i: Int, _ a: DYAweme) -> some View {
        let button = Button {
            if let selection {
                if selection.wrappedValue.contains(a.id) { selection.wrappedValue.remove(a.id) } else { selection.wrappedValue.insert(a.id) }
            } else { onOpen(i) }
        } label: {
            cell(a).overlay(alignment: .topLeading) {
                if let selection {
                    let on = selection.wrappedValue.contains(a.id)
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title3).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, on ? Color.pink : Color.black.opacity(0.35))
                        .padding(6)
                        .accessibilityIdentifier(on ? "douyin.grid.selected" : "douyin.grid.unselected")
                }
            }
        }
            .buttonStyle(.plain)
            .accessibilityIdentifier("douyin.grid.item.\(a.id)")
            .id(a.id)
            .onAppear { if a.id == focusID { focusVisible = true } }
            .onDisappear { if a.id == focusID { focusVisible = false } }
        if selection == nil, let onRemove, let removeTitle {
            button.contextMenu {
                Button(removeTitle, systemImage: "minus.circle", role: .destructive) { onRemove(a) }
                    .accessibilityIdentifier("douyin.grid.remove")
            }
        } else {
            button
        }
    }

    var body: some View {


        GeometryReader { outer in
          ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: cols, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, a in
                        gridButton(i, a)
                    }
                }
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(24)
                } else if loading {
                    ProgressView().tint(.primary).padding(24)
                } else if items.isEmpty {
                    Text("这里还没有内容").font(.footnote).foregroundStyle(.secondary).padding(40)
                } else if hasMore {
                    Color.clear
                        .frame(height: 40)
                        .background(
                            GeometryReader { g in
                                Color.clear.preference(key: DYBottomYKey.self, value: g.frame(in: .named("ddgrid")).minY)
                            }
                        )
                }
            }
            .coordinateSpace(name: "ddgrid")
            .modifier(DYOptionalRefresh(action: onRefresh))
            .onPreferenceChange(DYBottomYKey.self) { y in
                guard y < outer.size.height - 16 else { return }
                if loadOnlyOnUserScroll {
                    guard userScrolled else { return }
                    userScrolled = false
                }
                onLoadMore()
            }
            .onScrollPhaseChange { _, phase in
                if loadOnlyOnUserScroll, phase == .interacting { userScrolled = true }
            }
            .overlay(alignment: .bottom) {
                if let focusID, !focusVisible, items.contains(where: { $0.id == focusID }) {
                    Button {
                        withAnimation(.snappy) { proxy.scrollTo(focusID, anchor: .center) }
                        DYLiveModel.log("DDAUTHOR jump-to-recent id=\(focusID)")
                    } label: {
                        Label("定位到刚刚看过", systemImage: "scope")
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.bottom, 20)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("douyin.author.jumpRecent")
                }
            }
            .animation(.snappy, value: focusVisible)
          }
        }
    }

    private func cell(_ a: DYAweme) -> some View {
        Color.black.opacity(0.4)
            .aspectRatio(3/4, contentMode: .fit)
            .overlay {
                CachedAsyncImage(url: a.cover.flatMap(URL.init(string:))) { img in img.resizable().scaledToFill() }
                    placeholder: { Color.white.opacity(0.06) }
            }
            .clipped()
            .overlay {
                if a.id == focusID {
                    Rectangle().strokeBorder(Color.white.opacity(0.9), lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if a.id == focusID {
                    Text("刚刚看过")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(Color.black.opacity(0.6), in: .rect(cornerRadius: 4))
                        .padding(5)
                        .accessibilityIdentifier("douyin.grid.recent")
                }
            }
            .overlay(alignment: .topTrailing) {
                if !a.images.isEmpty {
                    Image(systemName: "photo.on.rectangle").font(.caption).foregroundStyle(.white).padding(6)
                        .shadow(radius: 2)
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    if !a.desc.isEmpty {
                        Text(a.desc).font(.caption2).lineLimit(2)
                    }
                    Label(showsPlayCount ? a.stats.play.map(DYFormat.count) ?? "—" : DYFormat.count(a.stats.digg),
                          systemImage: showsPlayCount ? "play" : "heart")
                        .font(.caption2.weight(.semibold))
                        .accessibilityLabel(showsPlayCount ? "播放量 \(a.stats.play.map(String.init) ?? "未提供")" : "点赞量 \(a.stats.digg)")
                        .accessibilityIdentifier(showsPlayCount ? "douyin.grid.playCount" : "douyin.grid.likeCount")
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 2)
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
            .clipped()
            .contentShape(Rectangle())
    }
}

private struct DYBottomYKey: PreferenceKey {
    static var defaultValue: CGFloat = .greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}





@Observable @MainActor
final class DYListPlayback {
    var items: [DYAweme]
    var currentID: String?
    var resume: [String: Double] = [:]
    var liked: Set<String>
    var collected: Set<String>
    var loadingMore = false
    @ObservationIgnored private var offlineCheckpoint: DYOfflineVideoStore.PlaybackCheckpoint?

    init(items: [DYAweme], start: Int) {
        self.items = items
        currentID = items.indices.contains(start) ? items[start].id : items.first?.id
        liked = Set(items.filter { $0.userDigged == 1 }.map(\.id))
        collected = Set(items.filter { $0.isCollect == 1 }.map(\.id))
    }

    func restoreOfflineCheckpoint(_ checkpoint: DYOfflineVideoStore.PlaybackCheckpoint) {
        offlineCheckpoint = checkpoint
        resume[checkpoint.id] = checkpoint.seconds
    }

    func updateOfflineItems(_ saved: [DYAweme]) {
        let oldIDs = Set(items.map(\.id))
        let oldIndex = items.firstIndex { $0.id == currentID } ?? 0
        let newItems = saved.filter { !oldIDs.contains($0.id) }
        liked.formUnion(newItems.filter { $0.userDigged == 1 }.map(\.id))
        collected.formUnion(newItems.filter { $0.isCollect == 1 }.map(\.id))
        items = saved
        if !saved.contains(where: { $0.id == currentID }) {
            currentID = saved.isEmpty ? nil : saved[min(oldIndex, saved.count - 1)].id
        }
    }

    func saveOfflineCheckpoint(_ id: String, seconds: Double, periodic: Bool = false) {
        guard id == currentID, seconds.isFinite, seconds >= 0 else { return }
        let checkpoint = DYOfflineVideoStore.PlaybackCheckpoint(id: id, seconds: seconds)
        if let previous = offlineCheckpoint, previous.id == id,
           abs(previous.seconds - seconds) < (periodic ? 5 : 0.10) { return }
        if DYOfflineVideoStore.saveCheckpoint(checkpoint) { offlineCheckpoint = checkpoint }
    }
}

struct DYListPlayer: View {
    @State private var searchSession: DYSearchSession?
    @State private var searchIsSplit = false
    let bridge: DouyinBridge
    let title: String
    @State private var playback: DYListPlayback


    @State private var scrollPos: String?
    let loadMore: (() async -> [DYAweme])?
    let onAuthor: (DYAweme) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preloader = DYPreloader()
    @State private var showComments = false
    @State private var toast: String?
    @State private var showSettings = false
    @State private var web: DYWebTarget?

    let commentFocus: DYCommentFocus?

    let hardStopOnDismiss: Bool

    @State private var coverLevel = DDPlayback.shared.coverDepth


    let presentsAuthor: Bool
    @State private var authorSheet: DYAweme.Author?
    let offlineLibrary: Bool
    @State private var networkIsOffline = false
    @State private var failedOfflineVideos: Set<String> = []
    @State private var userScrolling = false
    @State private var scrollEndTask: Task<Void, Never>?

    init(bridge: DouyinBridge, title: String, items: [DYAweme], start: Int,
         loadMore: (() async -> [DYAweme])? = nil, onAuthor: @escaping (DYAweme) -> Void,
         commentFocus: DYCommentFocus? = nil, hardStopOnDismiss: Bool = false, presentsAuthor: Bool = false) {
        self.init(bridge: bridge, title: title, playback: DYListPlayback(items: items, start: start),
                  loadMore: loadMore, onAuthor: onAuthor, commentFocus: commentFocus,
                  hardStopOnDismiss: hardStopOnDismiss, presentsAuthor: presentsAuthor)
    }

    init(bridge: DouyinBridge, title: String, playback: DYListPlayback,
         loadMore: (() async -> [DYAweme])? = nil, onAuthor: @escaping (DYAweme) -> Void,
         commentFocus: DYCommentFocus? = nil, hardStopOnDismiss: Bool = false, presentsAuthor: Bool = false,
         offlineLibrary: Bool = false) {
        self.bridge = bridge; self.title = title
        self.presentsAuthor = presentsAuthor
        self.commentFocus = commentFocus
        self.offlineLibrary = offlineLibrary
        _networkIsOffline = State(initialValue: offlineLibrary && DYOfflineDownloads.shared.isOffline)
        self.hardStopOnDismiss = hardStopOnDismiss
        _showComments = State(initialValue: commentFocus != nil)
        _playback = State(initialValue: playback)
        self.loadMore = loadMore
        self.onAuthor = onAuthor
    }

    private var current: DYAweme? { playback.items.first { $0.id == playback.currentID } }
    private var allowsOnlineActions: Bool { !offlineLibrary || !networkIsOffline }

    var body: some View {
        DYCommentPlayerLayout(bridge: bridge, aweme: current, showComments: $showComments, focus: commentFocus,
                              onBack: { dismiss() }, backIdentifier: offlineLibrary ? "offline.library.close" : "douyin.list.back",
                              allowsComments: allowsOnlineActions, allowsResidentComments: !offlineLibrary) { insets in
            ZStack(alignment: .topLeading) {
                Color.ddBackground.ignoresSafeArea()
                pager(insets)
                if let t = toast {
                    Text(t).font(.footnote.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(.black.opacity(0.62)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                }
            }
        }

        .dyEdgeBack(enabled: searchSession == nil) { dismiss() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(offlineLibrary ? "offline.library.content" : "douyin.list.player")
        .accessibilityValue(playback.currentID ?? "")
        .accessibilityAction(.escape) { dismiss() }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            Text(playback.currentID ?? "-")
                .font(.caption2).opacity(0.01)
                .accessibilityIdentifier(offlineLibrary ? "offline.library.currentID" : "douyin.list.currentID")
                .allowsHitTesting(false)
        }
        #endif
        .modifier(DYSearchPresentation(bridge: bridge, session: $searchSession, isSplit: $searchIsSplit,
                                      onOpen: { showComments = false }))
        .onChange(of: showComments) { _, shown in if shown { searchSession = nil } }


        .environment(\.duoSystemBars, true)
        .environment(\.duoCleanScreen, false)
        .environment(\.duoInlineVideoNavigation, false)
        .environment(\.ddCoverLevel, offlineLibrary ? 0 : coverLevel)
        .onReceive(DYOfflineDownloads.shared.$isOffline.removeDuplicates()) { offline in
            guard offlineLibrary else { return }
            networkIsOffline = offline
            if offline { showComments = false }
        }
        .onChange(of: playback.currentID) { old, new in
            if new == nil, let old, playback.items.contains(where: { $0.id == old }) {
                playback.currentID = old
                return
            }
            guard let i = playback.items.firstIndex(where: { $0.id == new }) else { return }
            if offlineLibrary {
                let id = playback.items[i].id
                scrollPos = id
                playback.saveOfflineCheckpoint(id, seconds: playback.resume[id] ?? 0)
                return
            }
            preloader.update(playback.items, current: i)

            if i >= playback.items.count - 4, let loadMore, !playback.loadingMore {
                playback.loadingMore = true
                Task {
                    let more = await loadMore()
                    let seen = Set(playback.items.map(\.id))
                    playback.items.append(contentsOf: more.filter { !seen.contains($0.id) })
                    playback.loadingMore = false
                }
            }
        }
        .onAppear {
            if !offlineLibrary, let i = playback.items.firstIndex(where: { $0.id == playback.currentID }) {
                preloader.update(playback.items, current: i)
            }
        }
        .onDisappear {
            scrollEndTask?.cancel()
            preloader.clear()
            if hardStopOnDismiss {


                DDAudioEngineHub.shared.pauseAll()
                DYLiveModel.log("DDSHAREPLAY close hard-stop")
            }
        }
        .environment(\.dyOpenSettings, { if !offlineLibrary { showSettings = true } })
        .sheet(isPresented: $showSettings, onDismiss: { DDPlayback.shared.releaseCover() }) {
            DYSettingsScreen()
                .onAppear { DDPlayback.shared.pauseAll(reason: .cover) }
        }
        .fullScreenCover(item: $web) { t in DouyinWebScreen(start: t.url) }
        .modifier(DYCollectPromptHost(owner: .list))
        .sheet(item: $authorSheet, onDismiss: { if !offlineLibrary { DDPlayback.shared.releaseCover() } }) { a in
            NavigationStack {
                DYAuthorScreen(bridge: bridge, author: a, onWeb: { url in
                    authorSheet = nil
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { web = DYWebTarget(url: url) }
                })
            }
            .onAppear { if !offlineLibrary { DDPlayback.shared.pauseAll(reason: .cover) } }
        }
    }

    @ViewBuilder private func pager(_ insets: EdgeInsets) -> some View {
        @Bindable var playback = playback
        if offlineLibrary {
            DYFeedPager(items: playback.items, currentID: $playback.currentID, scrollID: $scrollPos,
                        userScrolling: $userScrolling, scrollEndTask: $scrollEndTask) { item, _ in
                page(item, insets: insets)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("offline.library.player")
        } else {
            ScrollView(.vertical) {
                DYPagerStack(items: playback.items, currentID: playback.currentID, page: { item in
                    page(item, insets: insets)
                })
                .scrollTargetLayout()
                .background(DYPagingSpeedBridge(ids: playback.items.map(\.id), currentID: $playback.currentID))
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $scrollPos, anchor: .center)
            .onAppear { scrollPos = playback.currentID }
            .onChange(of: playback.currentID) { _, new in if scrollPos != new { scrollPos = new } }
            .scrollIndicators(.hidden)
            .ignoresSafeArea()
        }
    }

    @ViewBuilder private func page(_ item: DYAweme, insets: EdgeInsets) -> some View {
        let video = DYVideoPage(
            item: item, isCurrent: item.id == playback.currentID && (!offlineLibrary || (authorSheet == nil && web == nil)),
            insets: insets, resume: playback.resume[item.id],
            liked: playback.liked.contains(item.id), collected: playback.collected.contains(item.id),
            onLike: { toggleLike(item.id, force: nil) }, onCollect: { toggleCollect(item.id) },
            onDoubleTap: { toggleLike(item.id, force: true) },
            onComments: { if requireConnection() { showComments.toggle() } },
            onSearch: { if requireConnection() {
                DYSearchSession.transition { showComments = false; searchSession = DYSearchSession() }
            } },
            onAuthor: { if requireConnection() {
                if presentsAuthor { authorSheet = item.author } else { onAuthor(item) }
            } },
            onSavePosition: {
                guard $0.isFinite, $0 >= 0 else { return }
                playback.resume[item.id] = $0
                if offlineLibrary { playback.saveOfflineCheckpoint(item.id, seconds: $0) }
            },
            preloader: preloader, bridge: allowsOnlineActions ? bridge : nil, onToast: { show($0) },
            moreExtras: offlineLibrary ? AnyView(EmptyView()) : AnyView(Section { DYSettingsButton() }),
            onEnded: { playNext(after: item.id) }
        )
        if offlineLibrary {
            video.environment(\.dyOfflineVideoPlayback,
                DYOfflinePlaybackContext(id: item.id, localOnly: true,
                    position: playback.items.firstIndex { $0.id == item.id }.map { $0 + 1 },
                    total: playback.items.count, onFailure: { skipFailedOfflineVideo(item.id) }, inLibrary: true,
                    onPositionUpdate: { playback.saveOfflineCheckpoint(item.id, seconds: $0, periodic: true) },
                    onlineActionsAllowed: allowsOnlineActions))
        } else {
            video
        }
    }

    private func requireConnection() -> Bool {
        guard allowsOnlineActions else { show("联网后可用"); return false }
        return true
    }

    private func skipFailedOfflineVideo(_ id: String) {
        guard playback.currentID == id else { return }
        failedOfflineVideos.insert(id)
        let playable = nextOfflineVideo(after: id)
        if let playable { advance(from: id, to: playable.id) }
        else { show("这个离线视频无法播放") }
    }

    private func nextOfflineVideo(after id: String) -> DYAweme? {
        guard let i = playback.items.firstIndex(where: { $0.id == id }) else { return nil }
        return playback.items.dropFirst(i + 1).first {
            !failedOfflineVideos.contains($0.id) && DYOfflineVideoStore.localURL($0.id) != nil
        }
    }



    private func advance(from: String, to: String) {
        if !DYPagerAdvance.request(from: from, to: to) { withAnimation { playback.currentID = to } }
    }

    private func playNext(after id: String) {
        if offlineLibrary {
            guard playback.currentID == id else { return }
            if let next = nextOfflineVideo(after: id) { advance(from: id, to: next.id) }
            return
        }
        guard let i = playback.items.firstIndex(where: { $0.id == id }) else { return }
        if i + 1 < playback.items.count { advance(from: id, to: playback.items[i + 1].id); return }
        guard let loadMore, !playback.loadingMore else { return }
        playback.loadingMore = true
        Task {
            let more = await loadMore()
            let seen = Set(playback.items.map(\.id))
            playback.items.append(contentsOf: more.filter { !seen.contains($0.id) })
            playback.loadingMore = false
            if let j = playback.items.firstIndex(where: { $0.id == id }), j + 1 < playback.items.count {
                advance(from: id, to: playback.items[j + 1].id)
            }
        }
    }

    private func show(_ s: String) {
        toast = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if toast == s { toast = nil } }
    }

    private func toggleLike(_ id: String, force: Bool?) {
        guard requireConnection() else { return }
        let has = playback.liked.contains(id), want = force ?? !has
        guard want != has else { return }
        if want { playback.liked.insert(id) } else { playback.liked.remove(id) }
        Task {
            let r = try? await bridge.digg(id, like: want)
            if case .ok = r { return }
            if want { playback.liked.remove(id) } else { playback.liked.insert(id) }
            show(r.map { if case .notLoggedIn = $0 { return "抖音未登录" } else { return "点赞失败" } } ?? "点赞失败")
        }
    }

    private func toggleCollect(_ id: String) {
        guard requireConnection() else { return }
        let want = !playback.collected.contains(id)
        if want { playback.collected.insert(id) } else { playback.collected.remove(id) }
        Task {
            let r = try? await bridge.favorite(id, add: want)
            if case .ok = r {
                if want { DYCollectPrompt.shared.show(id, owner: .list) } else { show("已取消收藏") }
                return
            }
            if want { playback.collected.remove(id) } else { playback.collected.insert(id) }
            show("收藏失败")
        }
    }
}



@MainActor
final class DYPagedModel: ObservableObject {
    @Published var items: [DYAweme] = []
    @Published var loading = false
    @Published var error: String?
    @Published var hasMore = true
    private var cursor = "0"
    private let fetch: (String) async throws -> (items: [DYAweme], cursor: String, hasMore: Bool)

    init(fetch: @escaping (String) async throws -> (items: [DYAweme], cursor: String, hasMore: Bool)) {
        self.fetch = fetch
    }

    func reset() { items = []; cursor = "0"; hasMore = true; error = nil }


    func refresh() async {
        while loading { try? await Task.sleep(for: .milliseconds(100)) }
        loading = true
        defer { loading = false }
        do {
            let r = try await fetch("0")
            items = r.items.filter { $0.play != nil || !$0.images.isEmpty }
            hasMore = r.hasMore && !r.items.isEmpty && r.cursor != "0"
            cursor = r.cursor
            error = nil
        } catch {
            if items.isEmpty { self.error = error.localizedDescription }
            DYLiveModel.log("DDMINE refresh err " + error.localizedDescription)
        }
    }

    @discardableResult
    func loadMore() async -> [DYAweme] {
        guard !loading, hasMore else { return [] }
        loading = true
        defer { loading = false }
        do {
            let r = try await fetch(cursor)
            let seen = Set(items.map(\.id))
            let fresh = r.items.filter { !seen.contains($0.id) && ($0.play != nil || !$0.images.isEmpty) }
            items.append(contentsOf: fresh)
            hasMore = r.hasMore && !r.items.isEmpty && r.cursor != cursor
            cursor = r.cursor
            error = nil
            return fresh
        } catch {
            self.error = error.localizedDescription
            hasMore = false
            return []
        }
    }
}

@MainActor
struct DYListTarget: Identifiable {
    let id = UUID()
    let title: String
    let model: DYPagedModel?
    let playback: DYListPlayback

    init(title: String, items: [DYAweme], start: Int, model: DYPagedModel?) {
        self.title = title
        self.model = model
        playback = DYListPlayback(items: items, start: start)
    }
}




struct DYSearchScreen: View {
    let bridge: DouyinBridge
    let onAuthor: (DYAweme) -> Void
    private let onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var state: DYSearchSession
    @State private var open: DYListTarget?

    init(bridge: DouyinBridge, onAuthor: @escaping (DYAweme) -> Void, initialQuery: String = "",
         session: DYSearchSession? = nil, onClose: (() -> Void)? = nil) {
        self.bridge = bridge
        self.onAuthor = onAuthor
        self.onClose = onClose
        _state = State(initialValue: session ?? DYSearchSession(query: initialQuery))
    }

    @FocusState private var focused: Bool
    @Environment(\.dySearchInSplitPane) private var edgeIsSplitDivider
    @Environment(\.dyOpenLiveRoom) private var openLiveRoom
    @AppStorage("douyin_search_history_v1") private var historyRaw = ""

    private var history: [String] { historyRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        NavigationStack {
            searchContent
                .modifier(DYSearchBackToolbar(onBack: { if let onClose { onClose() } else { dismiss() } }))
                .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        }

        .dyEdgeBack(enabled: !edgeIsSplitDivider) { if let onClose { onClose() } else { dismiss() } }
    }

    private var searchContent: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.primary.opacity(0.6))
                        .fixedSize().accessibilityHidden(true)
                    TextField("", text: $state.keyword, prompt: Text("搜索视频").foregroundStyle(Color.primary.opacity(0.45)))
                        .foregroundStyle(Color.primary)
                        .focused($focused)
                        .submitLabel(.search)
                        .onSubmit { run(state.keyword) }
                        .accessibilityIdentifier("douyin.search.field")
                    if !state.keyword.isEmpty {
                        Button { state.keyword = ""; state.lastRun = ""; state.model = nil; focused = true } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.primary.opacity(0.5))
                        }
                        .accessibilityLabel("清空搜索")
                        .accessibilityIdentifier("douyin.search.clear")
                        .fixedSize()
                    }
                }
                .padding(.horizontal, 12).frame(height: 38)
                .background(Capsule().fill(Color.primary.opacity(0.12)))
                Button("搜索") { run(state.keyword) }.foregroundStyle(Color.primary).font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("douyin.search.submit")
                    .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18).padding(.bottom, 12)

            if state.model != nil {
                resultsSection
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if !state.suggestions.isEmpty && !state.keyword.isEmpty {
                            ForEach(state.suggestions) { s in
                                Button { state.keyword = s.word; run(s.word) } label: {
                                    HStack {
                                        Image(systemName: "magnifyingglass").foregroundStyle(Color.primary.opacity(0.45))
                                        Text(s.word).foregroundStyle(Color.primary)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 16).padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        } else if !history.isEmpty {
                            HStack {
                                Text("搜索历史").font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                                Spacer()
                                Button("清空") { historyRaw = "" }.font(.caption).foregroundStyle(Color.primary.opacity(0.6))
                            }
                            .padding(16)
                            FlowTags(tags: history) { w in state.keyword = w; run(w) }
                                .padding(.horizontal, 16)
                        }
                        if !state.hot.isEmpty && (state.suggestions.isEmpty || state.keyword.isEmpty) {
                            hotSection
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(Color.ddBackground.ignoresSafeArea())
        .task {
            guard state.hot.isEmpty else { return }
            #if DEBUG
            if ProcessInfo.processInfo.environment["RETIK_SEARCH_FIXTURE"] == "1" {
                state.hot = [DYHot(word: "开放之门：深圳", hot: 0, pos: nil),
                             DYHot(word: "手工敲虾到底有多好吃", hot: 11_103_000, pos: 1),
                             DYHot(word: "课本里的逍遥游有画面了", hot: 10_098_000, pos: 2),
                             DYHot(word: "解锁 APEC 限定寻宝路线", hot: 9_440_000, pos: 3),
                             DYHot(word: "油价下调 加满一箱油少花约26元", hot: 9_293_000, pos: 4)]
                return
            }
            #endif
            let result = await bridge.hotSearch()
            guard !Task.isCancelled else { return }
            state.hot = result
        }
        .onAppear {
            guard !state.initialized else { return }
            state.initialized = true
            if !state.initialQuery.isEmpty {
                run(state.initialQuery)
            } else { focused = true }
            #if DEBUG
            if let w = ProcessInfo.processInfo.environment["RETIK_SEARCHKW"] { run(w) }
            else if ProcessInfo.processInfo.environment["RETIK_SEARCHCAT"] == "1" { run("猫") }
            #endif
        }
        .task(id: state.keyword) {
            let value = state.keyword
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                state.suggestions = []; return
            }
            guard value != state.lastRun else { return }
            state.model = nil
            #if DEBUG
            if ProcessInfo.processInfo.environment["RETIK_SEARCH_FIXTURE"] == "1" { return }
            #endif
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let result = await bridge.suggest(value)
            guard !Task.isCancelled else { return }
            state.suggestions = result
        }
        .fullScreenCover(item: $open, onDismiss: { state.presentsVideo = false }) { t in
            DYListPlayer(bridge: bridge, title: t.title, playback: t.playback,
                         loadMore: t.model.map { m in { await m.loadMore() } }, onAuthor: onAuthor, presentsAuthor: true)
        }
    }

    private var tabs: [DYSearchTab] {
        openLiveRoom == nil ? [.general, .video, .user] : DYSearchTab.allCases
    }


    @ViewBuilder private var resultsSection: some View {
        VStack(spacing: 8) {
            DYSearchTabBar(tabs: tabs, selected: Binding(get: { state.tab }, set: { selectTab($0) }))
            if !state.guide.isEmpty, state.tab == .general || state.tab == .video {
                DYSearchChips(words: state.guide, selected: Binding(get: { state.chip }, set: { selectChip($0) }))
            }
        }
        .padding(.bottom, 4)
        switch state.tab {
        case .general:
            if let model = state.model {
                generalResults(model)
            }
        case .video:
            if let model = state.videos {
                DYSearchResults(model: model, onOpen: { i in openVideo(model, i) })
            }
        case .user:
            if let pager = state.users {
                DYSearchUserList(pager: pager) { u in onAuthor(DYSearchAuthorStub.aweme(u.author)) }
            }
        case .live:
            if let pager = state.lives {
                DYSearchLiveList(pager: pager) { room in
                    DYLiveModel.log("DDSEARCH open-live room=\(room.id)")
                    openLiveRoom?(room)
                }
            }
        }
    }


    @ViewBuilder private func generalResults(_ model: DYPagedModel) -> some View {
        VStack(spacing: 0) {
            if let u = state.generalUsers.first {
                Button { onAuthor(DYSearchAuthorStub.aweme(u.author)) } label: { DYSearchUserRow(user: u) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("douyin.search.general.user")
                Divider().opacity(0.3)
            }
            DYSearchResults(model: model, onOpen: { i in openVideo(model, i) })
        }
    }

    private func openVideo(_ model: DYPagedModel, _ i: Int) {
        state.presentsVideo = true
        open = DYListTarget(title: "搜索：\(state.keyword)", items: model.items, start: i, model: model)
    }


    private var effectiveKeyword: String {
        guard let c = state.chip, !c.isEmpty else { return state.lastRun }
        return state.lastRun + " " + c
    }

    private func selectTab(_ t: DYSearchTab) {
        guard t != state.tab else { return }
        state.tab = t
        DYLiveModel.log("DDSEARCH tab-select \(t)")
        prepareTab(t)
    }

    private func selectChip(_ c: String?) {
        guard c != state.chip else { return }
        state.chip = c

        state.videos = nil
        startGeneral(keepGuide: true)
        if state.tab == .video { prepareTab(.video) }
    }

    private func prepareTab(_ t: DYSearchTab) {
        let w = effectiveKeyword
        switch t {
        case .general: if state.model == nil { startGeneral(keepGuide: true) }
        case .video:
            if state.videos == nil {
                let m = DYPagedModel { [bridge] cur in try await bridge.search(w, offset: cur) }
                state.videos = m
                Task { await m.loadMore() }
            }
        case .user:
            if state.users == nil { let kw = state.lastRun; state.users = DYSearchPager { [bridge] cur in try await bridge.searchUsers(kw, offset: cur) } }
        case .live:
            if state.lives == nil { let kw = state.lastRun; state.lives = DYSearchPager { [bridge] cur in try await bridge.searchLive(kw, offset: cur) } }
        }
    }


    private func startGeneral(keepGuide: Bool) {
        let w = effectiveKeyword
        let session = state
        let m = DYPagedModel { [bridge] cur in
            let r = try await bridge.searchGeneral(w, offset: cur)
            if cur == "0" {
                await MainActor.run {
                    session.generalUsers = r.users
                    if !keepGuide || session.guide.isEmpty { session.guide = r.guide }
                }
            }
            return (r.items, r.cursor, r.hasMore)
        }
        state.model = m
        Task { await m.loadMore() }
    }

    private var hotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("抖音热搜").font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                .padding(.top, 20)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .leading)],
                      alignment: .leading, spacing: 6) {
                ForEach(state.hot) { item in
                    Button { run(item.word) } label: { DYHotSearchRow(item: item) }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("douyin.search.hot.\(item.pos ?? 0)")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 24)
    }

    private func run(_ word: String) {
        let w = word.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty else { return }
        focused = false
        state.suggestions = []
        state.lastRun = w
        state.keyword = w
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_SEARCH_FIXTURE"] == "1" {
            let items = ProcessInfo.processInfo.environment["RETIK_PLAYBACK_FIXTURE"] == "1" || ProcessInfo.processInfo.environment["RETIK_GRID_FIXTURE"] == "1"
                ? Array(DYFeedModel.hashtagFixtures.dropFirst()) : []
            let model = DYPagedModel { _ in (items: items, cursor: "0", hasMore: false) }
            state.model = model
            Task { await model.loadMore() }
            return
        }
        #endif
        var h = history.filter { $0 != w }
        h.insert(w, at: 0)
        historyRaw = h.prefix(15).joined(separator: "\n")
        state.chip = nil
        state.guide = []
        state.generalUsers = []
        state.videos = nil
        state.users = nil
        state.lives = nil
        if !tabs.contains(state.tab) { state.tab = .general }
        startGeneral(keepGuide: false)
        if state.tab != .general { prepareTab(state.tab) }
    }
}


enum DYSearchAuthorStub {
    static func aweme(_ a: DYAweme.Author) -> DYAweme {
        DYAweme(id: "search-user-" + (a.secUid ?? a.name), desc: "", width: 0, height: 0, duration: 0, play: nil,
                cover: nil, images: [], author: a, stats: .init(digg: 0, comment: 0, collect: 0, share: 0),
                music: "", userDigged: nil, isCollect: nil)
    }
}

private struct DYSearchResults: View {
    @ObservedObject var model: DYPagedModel
    let onOpen: (Int) -> Void
    var body: some View {
        DYGrid(items: model.items, hasMore: model.hasMore, loading: model.loading, error: model.error,
               onLoadMore: { Task { await model.loadMore() } }, onOpen: onOpen, loadOnlyOnUserScroll: true)
    }
}


struct FlowTags: View {
    let tags: [String]
    let onTap: (String) -> Void
    var body: some View {
        FlowLayout(spacing: 8) {
            ForEach(tags, id: \.self) { t in
                Button { onTap(t) } label: {
                    Text(t).font(.subheadline).foregroundStyle(Color.primary)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(Color.primary.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? 360
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(ProposedViewSize(width: min(s.sizeThatFits(.unspecified).width, w), height: nil))
            if x + sz.width > w, x > 0 { x = 0; y += row + spacing; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height)
        }
        return CGSize(width: w, height: y + row)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(ProposedViewSize(width: min(s.sizeThatFits(.unspecified).width, bounds.width), height: nil))
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + spacing; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}



private struct DYLiquidGlassFramePreferenceKey: PreferenceKey {
    static let defaultValue: [AnyHashable: CGRect] = [:]

    static func reduce(value: inout [AnyHashable: CGRect], nextValue: () -> [AnyHashable: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct DYLiquidGlassSelectionGeometry {
    let center: CGFloat
    let midY: CGFloat
    let width: CGFloat
    let height: CGFloat
}

private struct DYLiquidGlassSegmentedPicker<Option: Identifiable>: View {
    let options: [Option]
    @Binding private var selection: Option
    private let title: (Option) -> String
    private let icon: (Option) -> String?
    private let onSelectionChanged: ((Option) -> Void)?
    private let accessibilityIdentifier: ((Option) -> String)?
    private let compact: Bool
    private let minItemWidth: CGFloat
    private let spacing: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionNamespace
    @State private var visualID: Option.ID
    @State private var itemFrames: [AnyHashable: CGRect] = [:]
    @State private var scrubCenter: CGFloat?
    @State private var scrubAnchorOffset: CGFloat = 0
    @State private var isScrubbing = false
    @State private var horizontalStretch: CGFloat = 0
    @State private var lastSelectionAt: Date?
    @State private var stretchGeneration = 0

    private let coordinateSpaceName = "dy-liquid-glass-segmented-picker"

    init(options: [Option], selection: Binding<Option>, title: @escaping (Option) -> String,
         icon: @escaping (Option) -> String? = { _ in nil },
         onSelectionChanged: ((Option) -> Void)? = nil,
         accessibilityIdentifier: ((Option) -> String)? = nil,
         compact: Bool = false, minItemWidth: CGFloat = 64, spacing: CGFloat = 6) {
        self.options = options
        self._selection = selection
        self.title = title
        self.icon = icon
        self.onSelectionChanged = onSelectionChanged
        self.accessibilityIdentifier = accessibilityIdentifier
        self.compact = compact
        self.minItemWidth = minItemWidth
        self.spacing = spacing
        self._visualID = State(initialValue: selection.wrappedValue.id)
    }

    private var selectedID: Option.ID { selection.id }
    private var optionIDs: [Option.ID] { options.map(\.id) }
    private var rowHeight: CGFloat { compact ? 44 : 48 }
    private var horizontalInset: CGFloat { compact ? 10 : 12 }
    private var rowMaxWidth: CGFloat { compact ? 680 : .infinity }
    private var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .spring(response: 0.34, dampingFraction: 0.78, blendDuration: 0.12)
    }

    var body: some View {
        ZStack(alignment: .leading) {
            if let geometry = selectionGeometry {
                selectionCapsule(geometry)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: spacing) {
                    ForEach(options) { option in
                        segment(option)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .scrollDisabled(isScrubbing)
        }
        .frame(maxWidth: rowMaxWidth)
        .frame(minHeight: rowHeight)
        .background {
            Capsule().fill(.clear).glassEffect(.regular, in: .capsule)
        }
        .overlay {
            Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7)
        }
        .coordinateSpace(name: coordinateSpaceName)
        .contentShape(Capsule())
        .simultaneousGesture(scrubGesture)
        .onPreferenceChange(DYLiquidGlassFramePreferenceKey.self) { itemFrames = $0 }
        .onAppear { syncVisualSelection() }
        .onChange(of: selectedID) { _, newID in externalSelectionChanged(newID) }
        .onChange(of: optionIDs) { _, _ in syncVisualSelection() }
        .accessibilityElement(children: .contain)
    }

    private func segment(_ option: Option) -> some View {
        let progress = labelProgress(for: option.id)
        return Button { choose(option) } label: {
            ZStack {
                label(option, weight: .medium, color: Color.primary.opacity(0.62))
                    .opacity(1 - progress)
                label(option, weight: .semibold, color: .primary)
                    .opacity(progress)
            }
            .frame(minWidth: minItemWidth, minHeight: rowHeight)
            .padding(.horizontal, horizontalInset)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: DYLiquidGlassFramePreferenceKey.self,
                    value: [AnyHashable(option.id): geometry.frame(in: .named(coordinateSpaceName))]
                )
            }
        }
        .accessibilityLabel(title(option))
        .accessibilityAddTraits(progress > 0.5 ? .isSelected : [])
        .accessibilityIdentifier(accessibilityIdentifier?(option) ?? title(option))
        .zIndex(1)
    }

    @ViewBuilder private func label(_ option: Option, weight: Font.Weight, color: Color) -> some View {
        HStack(spacing: 5) {
            if let symbol = icon(option), !symbol.isEmpty {
                Image(systemName: symbol)
            }
            Text(title(option)).lineLimit(1)
        }
        .font(.subheadline.weight(weight))
        .foregroundStyle(color)
        .accessibilityHidden(true)
    }

    private func selectionCapsule(_ geometry: DYLiquidGlassSelectionGeometry) -> some View {
        let lift = isScrubbing ? 0.026 : 0.012
        return Capsule()
            .fill(.clear)
            .frame(width: geometry.width, height: geometry.height)
            .matchedGeometryEffect(id: "dy-liquid-glass-selection", in: selectionNamespace,
                                   properties: .frame, anchor: .center, isSource: true)
            .glassEffect(.regular.interactive(), in: .capsule)
            .overlay {
                Capsule().strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.72), .white.opacity(0.16), .white.opacity(0.48)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ), lineWidth: 0.9
                )
            }
            .overlay(alignment: .top) {
                Capsule()
                    .fill(LinearGradient(colors: [.white.opacity(0.52), .white.opacity(0.04)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(height: 1)
                    .padding(.horizontal, 10)
                    .padding(.top, 1)
                    .blur(radius: 0.35)
                    .opacity(0.75)
            }
            .shadow(color: .white.opacity(0.13), radius: 1.2, y: -0.2)
            .scaleEffect(x: 1 + horizontalStretch + (isScrubbing ? 0.024 : 0), y: 1 + lift)
            .position(x: geometry.center, y: geometry.midY)
            .allowsHitTesting(false)
    }

    private var selectionGeometry: DYLiquidGlassSelectionGeometry? {
        if isScrubbing, let scrubCenter {
            return interpolatedGeometry(at: scrubCenter)
        }
        guard let frame = itemFrames[AnyHashable(visualID)] ?? itemFrames[AnyHashable(selectedID)] else { return nil }
        return DYLiquidGlassSelectionGeometry(center: frame.midX, midY: frame.midY,
                                               width: frame.width, height: frame.height)
    }

    private func interpolatedGeometry(at center: CGFloat) -> DYLiquidGlassSelectionGeometry? {
        let measured = options.compactMap { option -> (CGRect, CGFloat)? in
            guard let frame = itemFrames[AnyHashable(option.id)] else { return nil }
            return (frame, frame.midX)
        }.sorted { $0.1 < $1.1 }
        guard let first = measured.first, let last = measured.last else { return nil }
        let clamped = min(max(center, first.1), last.1)
        if let exact = measured.first(where: { abs($0.1 - clamped) < 0.5 }) {
            return DYLiquidGlassSelectionGeometry(center: clamped, midY: exact.0.midY,
                                                   width: exact.0.width, height: exact.0.height)
        }
        for pair in zip(measured, measured.dropFirst()) {
            let left = pair.0
            let right = pair.1
            guard clamped >= left.1, clamped <= right.1 else { continue }
            let span = max(right.1 - left.1, 1)
            let amount = (clamped - left.1) / span
            return DYLiquidGlassSelectionGeometry(
                center: clamped,
                midY: left.0.midY + (right.0.midY - left.0.midY) * amount,
                width: left.0.width + (right.0.width - left.0.width) * amount,
                height: max(left.0.height, right.0.height)
            )
        }
        let edge = abs(clamped - first.1) < abs(clamped - last.1) ? first.0 : last.0
        return DYLiquidGlassSelectionGeometry(center: clamped, midY: edge.midY,
                                               width: edge.width, height: edge.height)
    }

    private func labelProgress(for id: Option.ID) -> Double {
        guard let frame = itemFrames[AnyHashable(id)], let geometry = selectionGeometry else {
            return visualID == id ? 1 : 0
        }
        let influence = max(frame.width * 1.2, 1)
        return max(0, min(1, 1 - abs(frame.midX - geometry.center) / influence))
    }

    private func nearestOption(to center: CGFloat) -> Option? {
        let measured = options.compactMap { option -> (Option, CGRect)? in
            guard let frame = itemFrames[AnyHashable(option.id)] else { return nil }
            return (option, frame)
        }
        return measured.min { abs($0.1.midX - center) < abs($1.1.midX - center) }?.0
    }

    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                if !isScrubbing {
                    isScrubbing = true
                    let current = selectionGeometry?.center ?? value.startLocation.x
                    scrubAnchorOffset = value.startLocation.x - current
                    scrubCenter = current
                }
                let centers = options.compactMap { itemFrames[$0.id]?.midX }
                guard let first = centers.min(), let last = centers.max() else { return }
                let proposed = value.location.x - scrubAnchorOffset
                let center = min(max(proposed, first), last)
                scrubCenter = center
                if let option = nearestOption(to: center) {
                    updateDuringScrub(option)
                }
            }
            .onEnded { value in
                finishScrub(at: value.location.x - scrubAnchorOffset)
            }
    }

    private func choose(_ option: Option) {
        guard selection.id != option.id else { return }
        let now = Date()
        let rapid = lastSelectionAt.map { now.timeIntervalSince($0) < 0.24 } ?? false
        lastSelectionAt = now
        withAnimation(selectionAnimation) { visualID = option.id }
        selection = option
        if rapid { triggerStretch() }
        onSelectionChanged?(option)
    }

    private func updateDuringScrub(_ option: Option) {
        guard selection.id != option.id else { return }
        selection = option
        visualID = option.id
        onSelectionChanged?(option)
    }

    private func finishScrub(at center: CGFloat) {
        guard isScrubbing else { return }
        let target = nearestOption(to: center) ?? options.first
        guard let target else {
            isScrubbing = false
            scrubCenter = nil
            return
        }
        let changed = selection.id != target.id
        withAnimation(selectionAnimation) {
            isScrubbing = false
            scrubCenter = nil
            scrubAnchorOffset = 0
            visualID = target.id
            if changed { selection = target }
        }
        if changed {
            onSelectionChanged?(target)
            lastSelectionAt = Date()
        }
    }

    private func externalSelectionChanged(_ id: Option.ID) {
        guard options.contains(where: { $0.id == id }) else { return }
        if isScrubbing {
            visualID = id
        } else {
            withAnimation(selectionAnimation) { visualID = id }
        }
    }

    private func syncVisualSelection() {
        guard options.contains(where: { $0.id == selectedID }) else { return }
        if !isScrubbing { visualID = selectedID }
    }

    private func triggerStretch() {
        guard !reduceMotion else { return }
        stretchGeneration += 1
        let generation = stretchGeneration
        withAnimation(.easeOut(duration: 0.08)) { horizontalStretch = 0.06 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard generation == stretchGeneration else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) { horizontalStretch = 0 }
        }
    }
}

struct DYMineScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @AppStorage(DDChromeMode.key) private var chromeModeRaw = DDChromeMode.classic.rawValue
    let bridge: DouyinBridge
    let onLogin: () -> Void
    let onAuthor: (DYAweme) -> Void
    var onMessages: (() -> Void)? = nil

    var embedded = false


    @MainActor static var cachedUser: DYUser?
    @MainActor static var cachedModels: [DYListKind: DYPagedModel] = [:]
    @MainActor static var cachedKind: DYListKind = .post
    @State private var user: DYUser? = DYMineScreen.cachedUser
    @State private var userErr: String?
    @State private var kind: DYListKind = DYMineScreen.cachedKind
    @State private var models: [DYListKind: DYPagedModel] = DYMineScreen.cachedModels
    @State private var open: DYListTarget?
    @State private var relations: DYRelationsTarget?
    @State private var manageMsg: String?
    @State private var confirmClearHistory = false
    @State private var clearingHistory = false

    @State private var showLogin = false
    @State private var showAccounts = false

    @State private var showUpload = false

    @State private var managing = false
    @State private var picked: Set<String> = []
    @State private var batchBusy = false
    @State private var confirmBatch: DYMineBatch?
    @State private var moveTarget: [String]?

    @State private var collectSub: DYCollectSub = .video


    private static var autoLoginShownAt: Date?
    private var autoLoginShown: Bool {
        get { Self.autoLoginShownAt.map { Date().timeIntervalSince($0) < 120 } ?? false }
        nonmutating set { Self.autoLoginShownAt = newValue ? Date() : nil }
    }

    private func selectKind(_ value: DYListKind) {
        manageMsg = nil
        managing = false
        picked = []
        Self.cachedKind = value
        ensure(value)
    }

    var body: some View {
        NavigationStack {
            content

                .dyEdgeBack(enabled: !embedded && chromeModeRaw != DDChromeMode.duoClassic.rawValue) { dismiss() }
                .modifier(DYSystemTabBar())
                .navigationTitle(user?.name ?? "我的")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(embedded ? .hidden : .automatic, for: .navigationBar)
                .toolbar {
                    if !embedded && chromeModeRaw != DDChromeMode.duoClassic.rawValue {
                        ToolbarItem(placement: .navigation) { Button("返回", systemImage: "chevron.backward") { dismiss() } }
                    }

                    if !embedded {
                        ToolbarItem(placement: .primaryAction) {
                            Button("账号", systemImage: "person.2.circle") { showAccounts = true }
                                .accessibilityIdentifier("douyin.mine.accounts")
                        }
                    }
                }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dyOpenAccounts)) { _ in if embedded { showAccounts = true } }
        .sheet(isPresented: $showAccounts) {
            DYAccountsScreen(onChanged: { Task { await accountChanged() } },
                             onAddAccount: {

                                 Task {
                                     await DYAccountStore.shared.signOut()
                                     await accountChanged(showLoginAfter: true)
                                 }
                             })
        }

    }


    private func accountChanged(showLoginAfter: Bool = false) async {
        user = nil; userErr = nil; models = [:]
        Self.cachedUser = nil; Self.cachedModels = [:]
        bridge.reload()
        onLogin()
        try? await Task.sleep(for: .seconds(2))
        await loadSelf()
        if showLoginAfter { try? await Task.sleep(for: .milliseconds(400)); showLogin = true }
    }

    private func loadSelf() async {
        #if DEBUG

        if ProcessInfo.processInfo.environment["RETIK_SELF_FIXTURE"] == "1" {
            user = DYUser(name: "测试账号", avatar: nil, signature: "这是一段测试用的个人简介，用来检查页头布局。",
                          secUid: "fixture", uid: "1", followers: 1280, following: 96, likes: 35600, works: 42,
                          ip: "IP属地：广东", cover: nil)
            userErr = nil
            if user != nil { models = [:]; ensure(kind) }
            return
        }
        #endif
        let previous = user
        do {
            let u = try await bridge.selfProfile()
            user = u; userErr = nil
            Self.cachedUser = u
            await DYAccountStore.shared.remember(u)
        } catch {

            if user == nil { userErr = error.localizedDescription }
            DYLiveModel.log("DDMINE self err " + error.localizedDescription)
        }

        if let u = user, previous?.secUid != u.secUid || models.isEmpty {
            models = [:]; Self.cachedModels = [:]; ensure(kind)
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if embedded {

                HStack {
                    Text("我的").font(.title2.weight(.semibold))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 20)
                .frame(height: theme.messages.headerHeight)
                .accessibilityIdentifier("douyin.mine.title")
            }
            header
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            if user != nil {
                Button { showUpload = true } label: {
                    Label("发布作品", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent.color(for: scheme))
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
                .accessibilityIdentifier("douyin.mine.upload")
            }

            DYLiquidGlassSegmentedPicker(options: DYListKind.allCases, selection: $kind,
                                          title: { $0.title },
                                          accessibilityIdentifier: { "douyin.mine.\($0.rawValue)" },
                                          compact: true, minItemWidth: 64, spacing: 6)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            if kind == .collect && !managing {
                DYLiquidGlassSegmentedPicker(options: DYCollectSub.allCases, selection: $collectSub,
                                             title: { $0.title },
                                             accessibilityIdentifier: { "douyin.mine.collect.\($0.rawValue)" },
                                             compact: true, minItemWidth: 58, spacing: 6)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 6)
            }

            if (kind.supportsBatch && !(kind == .collect && collectSub != .video)) || kind == .history || manageMsg != nil {
                HStack(spacing: 10) {
                    if let manageMsg {
                        Text(manageMsg).font(.caption).foregroundStyle(.orange).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if kind.supportsBatch && !(kind == .collect && collectSub != .video) {
                        if managing {
                            Text("已选 \(picked.count)").font(.caption).foregroundStyle(.secondary)
                            Button("全选") { picked = Set(models[kind]?.items.map(\.id) ?? []) }
                                .font(.caption).accessibilityIdentifier("douyin.mine.batch.all")
                            Button("完成") { managing = false; picked = [] }
                                .font(.caption.weight(.semibold)).accessibilityIdentifier("douyin.mine.batch.done")
                        } else {
                            Button("管理", systemImage: "checklist") { managing = true; picked = []; manageMsg = nil }
                                .font(.caption).accessibilityIdentifier("douyin.mine.batch")
                        }
                    }
                    if kind == .history {
                        Button(clearingHistory ? "清空中…" : "清空历史", systemImage: "trash") { confirmClearHistory = true }
                            .font(.caption)
                            .disabled(clearingHistory)
                            .accessibilityIdentifier("douyin.mine.history.clear")
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 6)
            }

            if kind == .collect && collectSub != .video {
                Group {
                    switch collectSub {
                    case .folders: DYCollectsFoldersScreen(bridge: bridge, onAuthor: onAuthor, embedded: true)
                    case .music: DYCollectedMusicScreen(bridge: bridge, embedded: true)
                    case .mix: DYCollectedMixesScreen(bridge: bridge, onAuthor: onAuthor, embedded: true)
                    case .series: DYCollectedMixesScreen(bridge: bridge, onAuthor: onAuthor, series: true, embedded: true)
                    case .video: EmptyView()
                    }
                }
                .id(collectSub)
                .scrollContentBackground(.hidden)
            } else if let m = models[kind] {
                DYMineList(model: m, showsPlayCount: kind.isWorks,
                           removeTitle: kind == .later ? "移出稍后再看" : nil,
                           onRemove: kind == .later ? { a in Task { await removeLater(a, from: m) } } : nil,
                           onRefresh: { await pullRefresh(m) },
                           selection: managing && kind.supportsBatch ? $picked : nil) { i in
                    open = DYListTarget(title: kind.title, items: m.items, start: i, model: m)
                }
                .id(kind)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if managing && kind.supportsBatch { batchBar(m) }
                }
            }
        }
        .background(alignment: .top) {
            DYSelfProfileBackdrop(cover: user?.cover)
        }
        .background(Color.clear.ignoresSafeArea())
        .task {
            #if DEBUG

            if ProcessInfo.processInfo.environment["RETIK_COMMENT_ENTRY"] == "mine",
               let id = ProcessInfo.processInfo.environment["RETIK_VIDEO_ID"],
               let item = try? await bridge.awemeDetail(id) {
                open = DYListTarget(title: "评论布局回归", items: [item], start: 0, model: nil)
                return
            }
            #endif
            DYLiveModel.log("DDMINE appear cachedUser=\(user != nil) lists=\(models.count)")


            #if DEBUG
            let selfFixture = ProcessInfo.processInfo.environment["RETIK_SELF_FIXTURE"] == "1"
            #else
            let selfFixture = false
            #endif
            if !selfFixture, !autoLoginShown, !(await DYLoginState.hasSession()) {
                autoLoginShown = true
                DYLiveModel.log("DDAPPLOGIN auto-show (no sessionid)")
                showLogin = true
            }
            await loadSelf()

            if user == nil, !autoLoginShown, userErr?.contains("未登录") == true {
                autoLoginShown = true
                DYLiveModel.log("DDAPPLOGIN auto-show (profile 未登录)")
                showLogin = true
            }
        }
        .sheet(isPresented: $showLogin, onDismiss: {

            bridge.reload()
            Task { try? await Task.sleep(for: .seconds(2)); await loadSelf() }
            onLogin()
        }) {
            DYAppLoginScreen()
        }
        .onAppear { ensure(kind) }
        .onChange(of: kind) { _, k in
            manageMsg = nil
            managing = false
            picked = []
            Self.cachedKind = k
            ensure(k)
        }
        .confirmationDialog(confirmBatch?.title ?? "", isPresented: Binding(get: { confirmBatch != nil }, set: { if !$0 { confirmBatch = nil } }),
                            titleVisibility: .visible) {
            if let b = confirmBatch {
                Button(b.button, role: b.destructive ? .destructive : nil) { Task { await runBatch(b) } }
                    .accessibilityIdentifier("douyin.mine.batch.confirm")
            }
            Button("取消", role: .cancel) {}
        } message: { Text(confirmBatch?.message ?? "") }
        .sheet(item: Binding(get: { moveTarget.map { DYMoveRequest(ids: $0) } }, set: { moveTarget = $0?.ids })) { req in
            DYCollectsFolderPicker(bridge: bridge, ids: req.ids) { msg in
                manageMsg = msg; managing = false; picked = []
            }
        }

        .alert("清空观看历史？", isPresented: $confirmClearHistory) {
            Button("清空", role: .destructive) { Task { await clearHistory() } }
            Button("取消", role: .cancel) {}
        } message: { Text("清空后找不回来。") }
        .fullScreenCover(item: $open) { t in
            DYListPlayer(bridge: bridge, title: t.title, playback: t.playback,
                         loadMore: t.model.map { m in { await m.loadMore() } }, onAuthor: onAuthor, presentsAuthor: true)
        }
        .fullScreenCover(item: $relations) { t in
            DYRelationsScreen(bridge: bridge, kind: t.kind, uid: t.user.uid, secUid: t.user.secUid, manageFollowers: true)
        }
        .fullScreenCover(isPresented: $showUpload, onDismiss: {

            Task {
                await refreshProfile()
                models[.post] = nil; Self.cachedModels[.post] = nil
                if kind == .post { ensure(.post) }
            }
        }) {
            DYUploadScreen()
        }
    }



    private func pullRefresh(_ m: DYPagedModel) async {
        DYLiveModel.log("DDMINE pull-refresh kind=\(kind.rawValue)")
        async let profile: Void = refreshProfile()
        await m.refresh()
        await profile
        let current = kind
        for k in models.keys where k != current { models[k] = nil }
        Self.cachedModels = models
    }

    private func refreshProfile() async {
        if let u = try? await bridge.selfProfile() {
            user = u; userErr = nil
            Self.cachedUser = u
        }
    }


    private func removeLater(_ a: DYAweme, from m: DYPagedModel) async {
        do {
            switch try await bridge.removeWatchLater(a.id) {
            case .ok: m.items.removeAll { $0.id == a.id }; manageMsg = nil
            case .notLoggedIn: manageMsg = "抖音未登录"
            case .failed(let why): manageMsg = "没移出去：" + why
            }
        } catch { manageMsg = "没移出去：" + error.localizedDescription }
    }


    private func clearHistory() async {
        guard !clearingHistory else { return }
        clearingHistory = true
        defer { clearingHistory = false }
        do {
            switch try await bridge.clearHistory() {
            case .ok:
                manageMsg = nil
                if let m = models[.history] { m.reset(); await m.loadMore() }
            case .notLoggedIn: manageMsg = "抖音未登录"
            case .failed(let why): manageMsg = "没清掉：" + why
            }
        } catch { manageMsg = "没清掉：" + error.localizedDescription }
    }


    private func batchBar(_ m: DYPagedModel) -> some View {
        let ids = m.items.filter { picked.contains($0.id) }.map(\.id)
        return HStack(spacing: 10) {
            switch kind {
            case .post, .secret:
                Menu {
                    ForEach([DYWorkAction.makePublic, .friendsOnly, .makePrivate], id: \.rawValue) { a in
                        Button(a.title) { confirmBatch = .works(a, ids) }
                    }
                } label: { Label("可见范围", systemImage: "eye") }
                    .accessibilityIdentifier("douyin.mine.batch.visibility")
                Button("删除", systemImage: "trash", role: .destructive) { confirmBatch = .works(.delete, ids) }
                    .accessibilityIdentifier("douyin.mine.batch.delete")
            case .like:
                Button("取消喜欢", systemImage: "heart.slash", role: .destructive) { confirmBatch = .unlike(ids) }
                    .accessibilityIdentifier("douyin.mine.batch.unlike")
            case .collect:
                Button("放进收藏夹", systemImage: "folder.badge.plus") { moveTarget = ids }
                    .accessibilityIdentifier("douyin.mine.batch.move")
                Button("取消收藏", systemImage: "star.slash", role: .destructive) { confirmBatch = .uncollect(ids) }
                    .accessibilityIdentifier("douyin.mine.batch.uncollect")
            default: EmptyView()
            }
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.bordered)
        .disabled(ids.isEmpty || batchBusy)
        .overlay { if batchBusy { ProgressView() } }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.bar)
    }


    private func runBatch(_ b: DYMineBatch) async {
        guard !batchBusy, let m = models[kind] else { return }
        batchBusy = true
        defer { batchBusy = false }
        let chosen = m.items.filter { b.ids.contains($0.id) }
        do {
            let r: DYBatchResult
            switch b {
            case .works(let a, let ids): r = try await bridge.manageMyWorks(ids, action: a)
            case .unlike: r = try await bridge.cancelLikes(chosen)
            case .uncollect: r = try await bridge.cancelCollects(chosen)
            }
            switch r.result {
            case .ok:
                let done = Set(b.ids).subtracting(r.failedIDs)
                if b.removesFromList { m.items.removeAll { done.contains($0.id) } }
                manageMsg = r.failedIDs.isEmpty ? "\(b.button)完成（\(done.count) 条）" : "\(done.count) 条成功，\(r.failedIDs.count) 条没处理掉"
                picked = Set(r.failedIDs)
                if r.failedIDs.isEmpty { managing = false }
                if case .works(let a, _) = b {
                    await refreshProfile()

                    if a != .delete {
                        m.items.removeAll { done.contains($0.id) && ((kind == .secret) != (a == .makePrivate)) }
                        for other in [DYListKind.post, .secret] where other != kind { models[other] = nil; Self.cachedModels[other] = nil }
                    }
                }
            case .notLoggedIn: manageMsg = "抖音未登录"
            case .failed(let why): manageMsg = "\(b.button)失败：" + why
            }
        } catch { manageMsg = "\(b.button)失败：" + error.localizedDescription }
    }

    private func ensure(_ k: DYListKind) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_COMMENT_ENTRY"] == "mine" { return }
        if ProcessInfo.processInfo.environment["RETIK_GRID_FIXTURE"] == "1" {
            guard models[k] == nil else { return }

            let model = DYPagedModel { cur in
                DYLiveModel.log("DDMINE fixture fetch cursor=\(cur)")
                return (items: DYFeedModel.hashtagFixtures, cursor: "0", hasMore: false)
            }
            models[k] = model
            Task { await model.loadMore() }
            return
        }
        #endif
        guard models[k] == nil else { return }
        let m = DYPagedModel { [bridge] cur in
            let r = try await bridge.myList(k, cursor: cur)

            let noCover = r.items.filter { ($0.cover ?? "").isEmpty }.count
            let sample = r.items.first?.cover ?? "-"
            DYLiveModel.log("DDMINE list=\(k.rawValue) n=\(r.items.count) noCover=\(noCover) sample=\(sample)")
            return r
        }
        models[k] = m
        Self.cachedModels[k] = m
        Task { await m.loadMore() }
    }

    @ViewBuilder
    private var header: some View {
        if let u = user {
            DYUserHeader(user: u,
                         onFollowing: { relations = DYRelationsTarget(kind: .following, user: u) },
                         onFollowers: { relations = DYRelationsTarget(kind: .followers, user: u) })
        } else if let e = userErr {
            VStack(spacing: 10) {
                Text(e.contains("未登录") ? "还没登录抖音" : e).foregroundStyle(Color.primary.opacity(0.8)).font(.subheadline)
                Button("去登录") { showLogin = true }.buttonStyle(.borderedProminent).tint(.pink)
                    .accessibilityIdentifier("douyin.mine.login")
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
        } else {
            ProgressView().tint(.primary).frame(height: 80)
        }
    }
}

private struct DYMineList: View {
    @ObservedObject var model: DYPagedModel
    var showsPlayCount = false
    var removeTitle: String? = nil
    var onRemove: ((DYAweme) -> Void)? = nil
    var onRefresh: (() async -> Void)? = nil
    var selection: Binding<Set<String>>? = nil
    let onOpen: (Int) -> Void
    var body: some View {
        DYGrid(items: model.items, hasMore: model.hasMore, loading: model.loading, error: model.error,
               onLoadMore: { Task { await model.loadMore() } }, onOpen: onOpen, showsPlayCount: showsPlayCount,
               removeTitle: removeTitle, onRemove: onRemove, onRefresh: onRefresh, selection: selection)
    }
}


private struct DYSelfProfileBackdrop: View {
    let cover: String?

    private var url: URL? {
        guard let cover, !cover.isEmpty, let url = URL(string: cover),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    var body: some View {
        if let url {



            GeometryReader { geo in
                let inset = geo.safeAreaInsets
                let width = max(0, geo.size.width - inset.leading - inset.trailing)
                CachedAsyncImage(url: url, thumbnailMaxPixel: 1600) { image in
                    image.resizable().scaledToFill()
                        .frame(width: width, height: 240)
                        .clipped()
                        .overlay {
                            LinearGradient(
                                colors: [.ddBackground.opacity(0.88), .ddBackground.opacity(0.72), .ddBackground],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        }
                } placeholder: {
                    Color.clear
                }
                .frame(width: width, height: 240)
                .padding(.leading, inset.leading)
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct DYUserHeader: View {
    let user: DYUser

    var onFollowing: (() -> Void)? = nil
    var onFollowers: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                CachedAsyncImage(url: user.avatar.flatMap(URL.init(string:))) { img in img.resizable().scaledToFill() }
                    placeholder: { Color.primary.opacity(0.08) }
                    .frame(width: 76, height: 76)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                VStack(alignment: .leading, spacing: 6) {
                    Text(user.name).font(.title2.weight(.bold)).foregroundStyle(Color.primary)
                    if let ip = user.ip, !ip.isEmpty {
                        Label(ip, systemImage: "location")
                            .font(.caption)
                            .foregroundStyle(Color.primary.opacity(0.55))
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 0) {
                stat(user.likes, "获赞")
                    .frame(maxWidth: .infinity, alignment: .leading)
                statTap(user.following, "关注", onFollowing, "douyin.header.following")
                    .frame(maxWidth: .infinity, alignment: .leading)
                statTap(user.followers, "粉丝", onFollowers, "douyin.header.followers")
                    .frame(maxWidth: .infinity, alignment: .leading)
                stat(user.works, "作品")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !user.signature.isEmpty {
                Text(user.signature)
                    .font(.footnote)
                    .foregroundStyle(Color.primary.opacity(0.72))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .background {
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func stat(_ n: Int, _ t: String) -> some View {
        HStack(spacing: 4) {
            Text(DYFormat.count(n)).font(.subheadline.weight(.bold)).foregroundStyle(Color.primary)
            Text(t).font(.caption).foregroundStyle(Color.primary.opacity(0.6))
        }
    }
    @ViewBuilder
    private func statTap(_ n: Int, _ t: String, _ act: (() -> Void)?, _ id: String) -> some View {
        if let act {
            Button(action: act) {
                stat(n, t).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(id)
        } else {


            stat(n, t).accessibilityIdentifier(id)
        }
    }
}



struct DYAuthorScreen: View {
    let bridge: DouyinBridge
    let author: DYAweme.Author
    let onWeb: (URL) -> Void
    var onClose: (() -> Void)? = nil
    var onWorkPresentationChange: ((Bool) -> Void)? = nil

    var focusAwemeID: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var recentID: String?
    @State private var user: DYUser?
    @State private var err: String?
    @State private var posts: [DYAweme] = []
    @State private var cursor = "0"
    @State private var hasMore = true
    @State private var loading = false
    @State private var postErr: String?
    @State private var followed = false
    @State private var followUID: String?
    @State private var followBusy = false
    @State private var followMsg: String?
    @State private var blocked = false

    @State private var selfSec: String?
    @State private var blockBusy = false
    @State private var confirmBlock = false
    @State private var player: DYAuthorPlay?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let u = user {
                DYUserHeader(user: u)
            } else if let err {
                Text(err).foregroundStyle(Color.primary.opacity(0.7)).font(.footnote)
            } else {
                ProgressView().tint(.primary).frame(maxWidth: .infinity, minHeight: 72)
            }
            if let s = author.secUid, let u = URL(string: "https://www.douyin.com/user/\(s)") {
                Button {
                    close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { onWeb(u) }
                } label: {
                    Text("网页版")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.7))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("douyin.author.web")
            }
            if let followMsg {
                Text(followMsg).font(.caption2).foregroundStyle(.orange)
            }
            DYGrid(items: posts, hasMore: hasMore, loading: loading, error: postErr, onLoadMore: { requestMore() }, onOpen: { i in
                onWorkPresentationChange?(true)
                player = DYAuthorPlay(playback: DYListPlayback(items: posts, start: i))
            }, focusID: recentID)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("douyin.author.works")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .background(Color.ddBackground)
        .dyEdgeBack(enabled: edgeBackEnabled) { close() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.author.panel")
        .navigationBarBackButtonHidden()
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("返回", systemImage: "chevron.backward", action: close)
                    .accessibilityIdentifier("douyin.author.back")
            }
            .dyVerticalPreferred()
            ToolbarItem(placement: .primaryAction) { followButton }
                .dyVerticalPreferred()
            if canBlock {
                ToolbarItem(placement: .primaryAction) { blockMenu }
                    .dyVerticalPreferred()
            }
        }
        .alert(blocked ? "解除拉黑？" : "拉黑这个人？", isPresented: $confirmBlock) {
            Button(blocked ? "解除拉黑" : "拉黑", role: blocked ? nil : .destructive) { Task { await toggleBlock() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text(blocked ? "解除拉黑后，对方可以搜索到你，可以给你发私信" : "拉黑后，对方将无法搜索到你，也不能给你发私信")
        }
        .fullScreenCover(item: $player, onDismiss: {
            onWorkPresentationChange?(false)

            let last = DDNowPlaying.id
            if !last.isEmpty, posts.contains(where: { $0.id == last }) { recentID = last }
        }) { p in
            DYListPlayer(bridge: bridge, title: author.name.isEmpty ? "作品" : author.name, playback: p.playback,
                         loadMore: { await loadPosts() }, onAuthor: { _ in })
        }
        .task {
            guard let s = author.secUid else { err = "没有作者信息"; hasMore = false; return }
            async let profile: Void = loadProfile(s)
            async let state: Void = loadFollow(s)
            _ = await (profile, state)
            #if DEBUG



            if ProcessInfo.processInfo.environment["RETIK_AUTHOR_WORK_FIXTURE"] == "1",
               let id = ProcessInfo.processInfo.environment["RETIK_VIDEO_ID"],
               let item = try? await bridge.awemeDetail(id), item.author.secUid == s {
                posts = [item]
                hasMore = false
                return
            }
            #endif
            _ = await loadPosts()
            await locateRecent(s)
        }
    }


    private func locateRecent(_ sec: String) async {
        let candidate = focusAwemeID ?? (DDNowPlaying.id.isEmpty ? nil : DDNowPlaying.id)
        guard let id = candidate, !id.isEmpty else { return }
        if posts.contains(where: { $0.id == id }) { recentID = id; DYLiveModel.log("DDAUTHOR recent found page=1 id=\(id)"); return }
        guard hasMore, let item = try? await bridge.awemeDetail(id), item.author.secUid == sec else { return }
        for page in 2...30 {
            guard hasMore, !Task.isCancelled else { break }
            while loading { try? await Task.sleep(for: .milliseconds(120)) }
            _ = await loadPosts()
            if posts.contains(where: { $0.id == id }) {
                recentID = id
                DYLiveModel.log("DDAUTHOR recent found page=\(page) id=\(id)")
                return
            }
        }
        DYLiveModel.log("DDAUTHOR recent not found id=\(id) n=\(posts.count)")
    }

    private func close() { if let onClose { onClose() } else { dismiss() } }

    private var edgeBackEnabled: Bool { onClose == nil }


    private var canBlock: Bool {
        guard let sec = author.secUid, !sec.isEmpty, let me = selfSec, !me.isEmpty else { return false }
        return sec != me
    }

    private var blockMenu: some View {
        Menu {
            Button(blocked ? "解除拉黑" : "拉黑", systemImage: blocked ? "hand.raised.slash" : "hand.raised") { confirmBlock = true }
                .disabled(blockBusy)
                .accessibilityIdentifier("douyin.author.block")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("更多")
        .accessibilityIdentifier("douyin.author.more")
    }

    private func toggleBlock() async {
        guard !blockBusy else { return }
        guard let sec = author.secUid, !sec.isEmpty, let uid = followUID ?? author.uid, !uid.isEmpty else {
            followMsg = "还没拿到对方的账号信息，稍后再试"
            return
        }
        blockBusy = true
        defer { blockBusy = false }
        let want = !blocked
        do {
            switch try await bridge.blockUser(uid: uid, secUid: sec, block: want) {
            case .ok:

                await loadFollow(sec)
                blocked = want
                followMsg = want ? "已拉黑" : "已解除拉黑"
            case .notLoggedIn:
                followMsg = "抖音未登录"
            case .failed(let why):
                followMsg = (want ? "没拉黑：" : "没解除：") + why
            }
        } catch {
            followMsg = (want ? "没拉黑：" : "没解除：") + error.localizedDescription
        }
    }

    @ViewBuilder
    private var followButton: some View {
        let uid = followUID ?? author.uid
        Button(followBusy ? "处理中" : (followed ? "已关注" : "关注"),
               systemImage: followed ? "person.badge.minus" : "person.badge.plus") {
            Task { await toggleFollow() }
        }
        .disabled(followBusy || uid == nil || uid?.isEmpty == true)
        .accessibilityIdentifier("douyin.author.follow")
    }

    private func loadProfile(_ sec: String) async {
        do { user = try await bridge.userProfile(sec) } catch { err = error.localizedDescription }
    }

    private func loadFollow(_ sec: String) async {
        if let s = try? await bridge.followState(sec: sec) {
            followed = s.followed
            blocked = s.blocked
            if selfSec == nil { selfSec = try? await bridge.selfSecUid() }
            bridge.rememberFollow(author, followed: s.followed)
            if let uid = s.uid, !uid.isEmpty { followUID = uid }
        }
    }

    private func requestMore() {
        guard !loading, hasMore, author.secUid != nil else { return }
        loading = true
        Task { _ = await loadPosts(alreadyLocked: true) }
    }

    private func loadPosts(alreadyLocked: Bool = false) async -> [DYAweme] {
        guard hasMore, let sec = author.secUid else { return [] }
        if !alreadyLocked {
            guard !loading else { return [] }
            loading = true
        }
        defer { loading = false }
        do {
            let r = try await bridge.userPosts(sec, cursor: cursor)
            let seen = Set(posts.map(\.id))
            let fresh = r.items.filter { !seen.contains($0.id) }
            posts.append(contentsOf: fresh)
            hasMore = r.hasMore && !r.items.isEmpty && r.cursor != cursor
            cursor = r.cursor
            postErr = nil
            DYLiveModel.log("DDPOST sec=\(sec.prefix(8)) n=\(fresh.count) more=\(hasMore)")
            return fresh
        } catch {
            postErr = error.localizedDescription
            hasMore = false
            DYLiveModel.log("DDPOST error \(error.localizedDescription)")
            return []
        }
    }


    private func toggleFollow() async {
        guard let uid = followUID ?? author.uid, !uid.isEmpty, !followBusy else { return }
        followBusy = true
        defer { followBusy = false }
        let want = !followed
        do {
            switch try await bridge.followUser(uid, follow: want) {
            case .ok:
                followed = want
                bridge.rememberFollow(author, followed: want)
                followMsg = nil
            case .notLoggedIn:
                followMsg = "抖音未登录"
            case .failed(let why):
                followMsg = why
            }
        } catch {
            followMsg = error.localizedDescription
        }
    }
}

private struct DYAuthorPlay: Identifiable {
    let id = UUID()
    let playback: DYListPlayback
}



struct DYFollowFeed: View {
    @ObservedObject var bridge: DouyinBridge
    let insets: EdgeInsets
    let active: Bool
    let onAuthor: (DYAweme) -> Void
    let onLogin: () -> Void
    let onToast: (String) -> Void
    let onComments: (DYAweme) -> Void
    var onShowRecommendations: (() -> Void)? = nil

    var retainedList: DYPagedModelHolder? = nil

    var preservedSelection: Binding<String?>? = nil
    var onChannelDrag: ((CGFloat, CGFloat) -> Void)? = nil
    var onChannelDragEnd: ((CGFloat, CGFloat, CGFloat, Bool) -> Void)? = nil
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    @StateObject private var ownedList = DYPagedModelHolder()
    private var list: DYPagedModelHolder { retainedList ?? ownedList }
    @State private var ownedID: String?
    private var currentID: Binding<String?> { preservedSelection ?? $ownedID }

    @State private var scrollPos: String?
    @State private var preloader = DYPreloader()
    @State private var resume: [String: Double] = [:]
    @State private var liked: Set<String> = []
    @State private var collected: Set<String> = []

    var body: some View {
        let m = list.model(bridge)
        ZStack {
            if m.items.isEmpty {
                VStack(spacing: 12) {
                    if let e = m.error {
                        Text(e).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        HStack {
                            Button("重试") {
                                m.reset(); currentID.wrappedValue = nil
                                Task {
                                    await m.loadMore()
                                    currentID.wrappedValue = DYFollowFeedSelection.restored(preserved: nil, ids: m.items.map(\.id))
                                }
                            }
                                .buttonStyle(.borderedProminent)
                            Button("登录") { onLogin() }.buttonStyle(.bordered)
                        }
                    } else if m.loading || m.hasMore {
                        ProgressView().tint(.primary)
                        Text("加载关注…").font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("关注的人还没有新作品").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    DYPagerStack(items: m.items, currentID: currentID.wrappedValue, page: { item in
                            DYVideoPage(item: item, isCurrent: active && item.id == currentID.wrappedValue, insets: insets,
                                        resume: resume[item.id], liked: liked.contains(item.id) || item.userDigged == 1,
                                        collected: collected.contains(item.id) || item.isCollect == 1,
                                        onLike: { like(item.id, force: nil) }, onCollect: { collect(item.id) },
                                        onDoubleTap: { like(item.id, force: true) }, onComments: { onComments(item) },
                                        onAuthor: { onAuthor(item) }, onSavePosition: { resume[item.id] = $0 },
                                        preloader: preloader, bridge: bridge, onToast: onToast,
                                        onNavigateLeft: onChannelDrag == nil ? onShowRecommendations : nil,
                                        onChannelDrag: onChannelDrag, onChannelDragEnd: onChannelDragEnd)
                    })
                    .scrollTargetLayout()
                    .background(DYPagingSpeedBridge(ids: m.items.map(\.id), currentID: currentID))
                }
                .scrollTargetBehavior(.paging)
                .scrollPosition(id: $scrollPos, anchor: .center)
                .onAppear { scrollPos = currentID.wrappedValue }
                .onChange(of: currentID.wrappedValue) { _, new in if scrollPos != new { scrollPos = new } }
                .scrollIndicators(.hidden)
                .ignoresSafeArea()
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("douyin.follow.feed")
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
            guard m.items.isEmpty, let onChannelDrag,
                  abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
            onChannelDrag(value.translation.width, 0)
        }.onEnded { value in
            if let onChannelDragEnd, m.items.isEmpty {
                let horizontal = abs(value.translation.width) > abs(value.translation.height) * 1.2
                if horizontal {
                    onChannelDragEnd(value.translation.width, value.predictedEndTranslation.width, 0, false)
                } else {
                    onChannelDragEnd(0, 0, 0, true)
                }
                return
            }
            guard m.items.isEmpty, value.translation.width < -60,
                  abs(value.translation.width) > abs(value.translation.height) * 1.2 else { return }
            onShowRecommendations?()
        })
        .task {
            #if DEBUG

            if ProcessInfo.processInfo.environment["RETIK_COMMENT_ENTRY"] == "follow",
               let id = ProcessInfo.processInfo.environment["RETIK_VIDEO_ID"],
               let item = try? await bridge.awemeDetail(id) {
                m.items = [item]; m.hasMore = false; currentID.wrappedValue = item.id
                return
            }
            #endif
            if m.items.isEmpty { await m.loadMore() }
            let restored = DYFollowFeedSelection.restored(preserved: currentID.wrappedValue, ids: m.items.map(\.id))
            if currentID.wrappedValue != restored { currentID.wrappedValue = restored }
        }
        .onChange(of: currentID.wrappedValue) { old, new in
            if new == nil, let old, m.items.contains(where: { $0.id == old }) { currentID.wrappedValue = old; return }
            guard let i = m.items.firstIndex(where: { $0.id == new }) else { return }
            preloader.update(m.items, current: i)
            if i >= m.items.count - 4 { Task { await m.loadMore() } }
        }

        .onChange(of: active) { _, a in if !a { preloader.clear() } }
        .onDisappear { preloader.clear() }
    }

    private func like(_ id: String, force: Bool?) {
        let has = liked.contains(id), want = force ?? !has
        guard want != has else { return }
        if want { liked.insert(id) } else { liked.remove(id) }
        Task {
            let r = try? await bridge.digg(id, like: want)
            if case .ok = r { return }
            if want { liked.remove(id) } else { liked.insert(id) }
            onToast("点赞失败")
        }
    }

    private func collect(_ id: String) {
        let want = !collected.contains(id)
        if want { collected.insert(id) } else { collected.remove(id) }
        Task {
            let r = try? await bridge.favorite(id, add: want)
            if case .ok = r {
                if want { DYCollectPrompt.shared.show(id, owner: .feed) } else { onToast("已取消收藏") }
                return
            }
            if want { collected.remove(id) } else { collected.insert(id) }
            onToast("收藏失败")
        }
    }
}


@MainActor
final class DYPagedModelHolder: ObservableObject {
    private var m: DYPagedModel?
    private var sub: Any?
    func model(_ b: DouyinBridge) -> DYPagedModel {
        if let m { return m }
        let n = DYPagedModel { cur in try await b.followFeed(cursor: cur) }
        sub = n.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        m = n
        return n
    }

    func resetModel() {
        sub = nil
        m = nil
        objectWillChange.send()
    }
}


#if DEBUG

@MainActor enum DDSelfTest {
    static func run(_ b: DouyinBridge) async {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        func log(_ s: String) { DYLiveModel.log("DDSELF " + s) }
        await b.debugExportCookies()
        do { let u = try await b.selfProfile(); log("self ok name=\(u.name) likes=\(u.likes) works=\(u.works) sec=\(u.secUid.prefix(10))") }
        catch { log("self FAIL \(error.localizedDescription)") }
        for k in DYListKind.allCases {
            do {
                let r = try await b.myList(k, cursor: "0")
                let playable = r.items.filter { $0.play != nil || !$0.images.isEmpty }.count
                log("\(k.title) ok n=\(r.items.count) playable=\(playable) more=\(r.hasMore) cur=\(r.cursor) first=\(r.items.first?.desc.prefix(16) ?? "-")")
                if r.hasMore {
                    let r2 = try await b.myList(k, cursor: r.cursor)
                    log("\(k.title) page2 n=\(r2.items.count) dup=\(Set(r.items.map(\.id)).intersection(r2.items.map(\.id)).count)")
                }
            } catch { log("\(k.title) FAIL \(error.localizedDescription)") }
        }
        do { let r = try await b.followFeed(cursor: "0"); log("关注 ok n=\(r.items.count) more=\(r.hasMore) first=\(r.items.first?.author.name ?? "-")") }
        catch { log("关注 FAIL \(error.localizedDescription)") }
        do {
            let r = try await b.search("猫", offset: "0")
            log("搜索 ok n=\(r.items.count) more=\(r.hasMore) cur=\(r.cursor) first=\(r.items.first?.desc.prefix(16) ?? "-")")
            if r.hasMore { let r2 = try await b.search("猫", offset: r.cursor); log("搜索 page2 n=\(r2.items.count)") }
        } catch { log("搜索 FAIL \(error.localizedDescription)") }
        let sug = await b.suggest("猫"); log("联想 n=\(sug.count) first=\(sug.first?.word ?? "-")")
        log("done")
    }
}
#endif


extension ToolbarContent {
    @ToolbarContentBuilder func dyVerticalPreferred() -> some ToolbarContent {
        if #available(iOS 27.1, *) { self.axisBehavior(.verticalPreferred) }
        else { self }
    }
}



#if DEBUG
private struct DYSelfProfileBackdropPreview: View {
    let cover: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DYUserHeader(user: DYUser(
                name: "预览", avatar: nil, signature: "封面预览",
                secUid: "preview", uid: "0", followers: 12, following: 3,
                likes: 40, works: 5, ip: nil, cover: cover))
                .padding(16)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(alignment: .top) { DYSelfProfileBackdrop(cover: cover) }
        .background(Color.ddBackground)
    }
}

#Preview("无封面") {
    DYSelfProfileBackdropPreview(cover: nil)

}

#Preview("无效地址") {
    DYSelfProfileBackdropPreview(cover: "not a url")

}
#endif
