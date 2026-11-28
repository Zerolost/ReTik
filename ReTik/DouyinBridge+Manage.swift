import Foundation





struct DYManageResp: Decodable {
    let status: Int
    let statusCode: Int?
    let msg: String?

    var blockStatus: Int? = nil

    var removed: Int? = nil
}

extension DouyinBridge {


    static func manageResult(_ r: DYManageResp) -> DYActionResult {
        if r.statusCode == 8 || (r.msg ?? "").contains("未登录") { return .notLoggedIn }
        guard r.status == 200 else { return .failed(r.msg?.isEmpty == false ? r.msg! : "HTTP \(r.status)") }
        guard let code = r.statusCode else { return .failed("抖音没有回执，可能被拦下了") }
        if code == 0 { return .ok }
        return .failed(r.msg?.isEmpty == false ? r.msg! : "抖音返回 \(code)")
    }

    private func manage(_ js: String, _ args: [String: Any], tag: String) async throws -> DYManageResp {
        await ensureWriteReady()
        let d = try await call(js, args: args, attempts: 1)
        let r = try JSONDecoder().decode(DYManageResp.self, from: d)
        DYLiveModel.log("DDSEND \(tag) status=\(r.status) code=\(r.statusCode.map(String.init) ?? "nil") msg=\(r.msg ?? "-")")
        return r
    }


    func addWatchLater(_ awemeID: String) async throws -> DYActionResult {
        let r = try await manage(Self.watchLaterAddJS, ["id": awemeID], tag: "watchlater-add")
        if r.status == 200, r.statusCode == 4 { return .failed("稍后再看已达上限") }
        return Self.manageResult(r)
    }


    func removeWatchLater(_ awemeID: String) async throws -> DYActionResult {
        let r = try await manage(Self.watchLaterRemoveJS, ["id": awemeID], tag: "watchlater-remove")
        return Self.manageResult(r)
    }


    func clearHistory() async throws -> DYActionResult {
        let r = try await manage(Self.historyClearJS, [:], tag: "history-clear")
        return Self.manageResult(r)
    }



    func blockUser(uid: String, secUid: String, block: Bool) async throws -> DYActionResult {
        let r = try await manage(Self.blockJS, ["uid": uid, "sec": secUid, "type": block ? "1" : "0"],
                                 tag: block ? "block" : "unblock")
        let result = Self.manageResult(r)
        guard case .ok = result else { return result }
        guard r.blockStatus == (block ? 1 : 0) else { return .failed("抖音没有确认，请到对方主页核对") }
        return .ok
    }


    func removeFollower(secUid: String) async throws -> DYActionResult {
        let r = try await manage(Self.removeFollowerJS, ["sec": secUid], tag: "remove-follower")
        return Self.manageResult(r)
    }


    static let watchLaterAddJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const body = JSON.stringify({ item_to_playinfo: { [id]: { play_duration: 0, loop_status: 0 } }, action_type: 1 });
    const r = await req('POST', '/aweme/v1/web/watchlater/upsert/?' + q({}), body);
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, statusCode: d.status_code ?? null, msg: d.status_msg || null });
    """#

    static let watchLaterRemoveJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const body = JSON.stringify({ remove_item_ids: [id], remove_type: 0 });
    const r = await req('POST', '/aweme/v1/web/watchlater/remove/?' + q({}), body);
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, statusCode: d.status_code ?? null, msg: d.status_msg || null, removed: d.removed_num ?? null });
    """#

    static let historyClearJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const r = await req('POST', '/aweme/v1/web/history/clear/?' + q({}), '');
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, statusCode: d.status_code ?? null, msg: d.status_msg || null });
    """#

    static let blockJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const body = new URLSearchParams({ user_id: uid, sec_user_id: sec, block_type: type, source: '0' }).toString();
    const r = await req('POST', '/aweme/v1/web/user/block/?' + q({}), body);
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, statusCode: d.status_code ?? null, msg: d.status_msg || null, blockStatus: d.block_status ?? null });
    """#

    static let removeFollowerJS = #"""
    if (typeof sdkReady === 'function') await sdkReady(6000);
    const r = await req('POST', '/aweme/v1/web/remove/follower/?' + q({ sec_user_id: sec }), '');
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, statusCode: d.status_code ?? null, msg: d.status_msg || null });
    """#
}
