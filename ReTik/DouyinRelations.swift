

import SwiftUI



enum DYRelationKind: String {
    case following, followers
    var title: String { self == .following ? "关注" : "粉丝" }
}

struct DYRelationUser: Identifiable, Decodable, Equatable {
    let uid: String
    let secUid: String
    let name: String
    let avatar: String?
    let signature: String
    var id: String { uid.isEmpty ? secUid : uid }
}

private struct DYRelationPage: Decodable {
    let status: Int
    let items: [DYRelationUser]
    let hasMore: Bool
    let code: Int?
    let msg: String?
    var maxTime: Int = 0
    var minTime: Int = 0
    var total: Int = 0
}


struct DYRelationCursor: Equatable {
    var offset = 0
    var maxTime = 0
    var minTime = 0

    func stalled(by next: DYRelationCursor) -> Bool {
        next.offset == offset && next.maxTime == maxTime && next.minTime == minTime
    }
}


struct DYRelationsTarget: Identifiable {
    let id = UUID()
    let kind: DYRelationKind
    let user: DYUser
}



extension DouyinBridge {







    func relationList(_ kind: DYRelationKind, uid: String, secUid: String, cursor: DYRelationCursor) async throws -> (items: [DYRelationUser], next: DYRelationCursor, hasMore: Bool, total: Int) {
        let js = kind == .following ? Self.relationFollowingJS : Self.relationFollowerJS
        let d = try await call(js, args: ["uid": uid, "sec": secUid,
                                          "offset": String(cursor.offset),
                                          "maxTime": String(cursor.maxTime),
                                          "minTime": String(cursor.minTime)])
        let p = try JSONDecoder().decode(DYRelationPage.self, from: d)
        if p.code == 8 || (p.msg ?? "").contains("未登录") { throw DYError.bad("抖音未登录：右上「我的」→ 登录") }
        guard p.status == 200 else { throw DYError.blocked("HTTP \(p.status)") }



        var next = cursor
        next.offset = cursor.offset + p.items.count
        if kind == .followers, p.maxTime > 0 { next.maxTime = p.maxTime }
        return (p.items, next, p.hasMore, p.total)
    }



    private static let relationMap = #"""
    const rmap = x => x ? ({ uid: String(x.uid || ''), secUid: x.sec_uid || '', name: x.nickname || '',
      avatar: first(x.avatar_larger) || first(x.avatar_thumb), signature: x.signature || '' }) : null;
    """#

    static let relationFollowingJS = relationMap + #"""
    const r = await req('GET', '/aweme/v1/web/user/following/list/?' + q({ user_id: uid, sec_user_id: sec, offset: offset, min_time: String(minTime || 0), max_time: String(maxTime || 0), count: '20', source_type: '4', gps_access: '0', address_book_access: '0', is_top: '1' }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || (r.s === 200 ? null : (r.t || '').slice(0, 80)),
      items: (d.followings || []).map(rmap).filter(Boolean), hasMore: !!d.has_more,
      maxTime: Number(d.max_time || 0), minTime: Number(d.min_time || 0), total: Number(d.total || 0) });
    """#

    static let relationFollowerJS = relationMap + #"""
    const r = await req('GET', '/aweme/v1/web/user/follower/list/?' + q({ user_id: uid, sec_user_id: sec, offset: offset, min_time: String(minTime || 0), max_time: String(maxTime || 0), count: '20', source_type: '3', gps_access: '0', address_book_access: '0' }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || (r.s === 200 ? null : (r.t || '').slice(0, 80)),
      items: (d.followers || []).map(rmap).filter(Boolean), hasMore: !!d.has_more,
      maxTime: Number(d.max_time || 0), minTime: Number(d.min_time || 0), total: Number(d.total || 0) });
    """#
}



@MainActor
final class DYRelationModel: ObservableObject {
    @Published var items: [DYRelationUser] = []
    @Published var loading = false
    @Published var error: String?
    @Published var hasMore = true

    @Published var total = 0
    private var cursor = DYRelationCursor()
    private let fetch: (DYRelationCursor) async throws -> (items: [DYRelationUser], next: DYRelationCursor, hasMore: Bool, total: Int)

    init(fetch: @escaping (DYRelationCursor) async throws -> (items: [DYRelationUser], next: DYRelationCursor, hasMore: Bool, total: Int)) {
        self.fetch = fetch
    }

    func reset() { items = []; cursor = DYRelationCursor(); hasMore = true; error = nil; total = 0 }

    @discardableResult
    func loadMore() async -> [DYRelationUser] {
        guard !loading, hasMore else { return [] }
        loading = true
        defer { loading = false }
        do {
            let asked = cursor
            let r = try await fetch(asked)
            let seen = Set(items.map(\.id))
            let fresh = r.items.filter { !seen.contains($0.id) }
            items.append(contentsOf: fresh)
            if r.total > 0 { total = r.total }


            let timeStalled = asked.maxTime > 0 && r.next.maxTime == asked.maxTime
            hasMore = r.hasMore && !r.items.isEmpty && !timeStalled && !fresh.isEmpty
            DYLiveModel.log("DDREL page n=\(r.items.count) fresh=\(fresh.count) total=\(r.total) more=\(hasMore) next=\(r.next.offset)/\(r.next.maxTime)")
            cursor = r.next
            error = nil
            return fresh
        } catch {
            self.error = error.localizedDescription
            hasMore = false
            return []
        }
    }
}



struct DYRelationsScreen: View {
    let bridge: DouyinBridge
    let kind: DYRelationKind
    let uid: String
    let secUid: String
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: DYRelationModel
    @State private var open: DYRelationUser?

    private let manageFollowers: Bool
    @State private var removing: DYRelationUser?
    @State private var removeBusy = false
    @State private var removeMsg: String?

    init(bridge: DouyinBridge, kind: DYRelationKind, uid: String, secUid: String, manageFollowers: Bool = false) {
        self.bridge = bridge; self.kind = kind; self.uid = uid; self.secUid = secUid
        self.manageFollowers = manageFollowers && kind == .followers
        _model = StateObject(wrappedValue: DYRelationModel { cur in
            try await bridge.relationList(kind, uid: uid, secUid: secUid, cursor: cur)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.headline.weight(.semibold)).foregroundStyle(Color.primary)
                        .frame(width: 40, height: 40)
                }
                .accessibilityIdentifier("douyin.relations.back")

                Text(model.total > model.items.count ? "\(kind.title)（\(model.items.count)/\(model.total)）"
                                                     : "\(kind.title)（\(model.items.count)）")
                    .font(.headline).foregroundStyle(Color.primary).shadow(radius: 3)
                Spacer()
            }
            .padding(.leading, 22).padding(.top, 10)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.items) { u in
                        Button { open = u } label: { row(u) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("douyin.relations.row")
                            .contextMenu {
                                if manageFollowers, !u.secUid.isEmpty {
                                    Button("移除粉丝", systemImage: "person.badge.minus", role: .destructive) { removing = u }
                                        .accessibilityIdentifier("douyin.relations.remove")
                                }
                            }
                            .onAppear {

                                if u.id == model.items.last?.id { Task { await model.loadMore() } }
                            }
                    }
                    if model.loading {
                        ProgressView().tint(.primary).padding(.vertical, 20)
                    } else if let e = model.error {
                        Text(e).font(.footnote).foregroundStyle(Color.primary.opacity(0.7)).padding(.vertical, 20)
                    } else if !model.hasMore, !model.items.isEmpty {
                        Text("到底了").font(.caption).foregroundStyle(Color.primary.opacity(0.5)).padding(.vertical, 20)
                    } else if model.items.isEmpty {
                        Text(kind == .following ? "还没有关注任何人" : "还没有粉丝").font(.footnote)
                            .foregroundStyle(Color.primary.opacity(0.7)).frame(maxWidth: .infinity).padding(.top, 40)
                    }
                }
            }
        }
        .background(Color.ddBackground.ignoresSafeArea())
        .dyEdgeBack { dismiss() }
        .task { await model.loadMore() }
        .alert("移除这位粉丝？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("移除", role: .destructive) {
                if let u = removing { Task { await removeFollower(u) } }
                removing = nil
            }
            Button("取消", role: .cancel) { removing = nil }
        } message: { Text("\(removing?.name ?? "对方") 将不再关注你。") }
        .alert("没移除成", isPresented: Binding(get: { removeMsg != nil }, set: { if !$0 { removeMsg = nil } })) {
            Button("好", role: .cancel) { removeMsg = nil }
        } message: { Text(removeMsg ?? "请稍后重试") }
        .fullScreenCover(item: $open) { u in
            NavigationStack {
                DYAuthorScreen(bridge: bridge,
                               author: DYAweme.Author(name: u.name, avatar: u.avatar,
                                                      secUid: u.secUid.isEmpty ? nil : u.secUid,
                                                      uid: u.uid.isEmpty ? nil : u.uid),
                               onWeb: { _ in })
            }
        }
    }


    private func removeFollower(_ u: DYRelationUser) async {
        guard !removeBusy else { return }
        removeBusy = true
        defer { removeBusy = false }
        do {
            switch try await bridge.removeFollower(secUid: u.secUid) {
            case .ok:
                model.items.removeAll { $0.id == u.id }
                if model.total > 0 { model.total -= 1 }
            case .notLoggedIn: removeMsg = "抖音未登录"
            case .failed(let why): removeMsg = why
            }
        } catch { removeMsg = error.localizedDescription }
    }

    private func row(_ u: DYRelationUser) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(url: u.avatar.flatMap(URL.init(string:))) { img in img.resizable().scaledToFill() }
                placeholder: { Color.primary.opacity(0.1) }
                .frame(width: 48, height: 48).clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(u.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                if !u.signature.isEmpty {
                    Text(u.signature).font(.caption).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
}
