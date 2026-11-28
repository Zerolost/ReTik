import Foundation









struct DYAccountLoginExtras: Codable, Equatable {

    var webStorage: [String: String] = [:]

    var nativeJar: [String: String]? = nil

    var nativeTicket: Data? = nil

    var nativeKey: String? = nil

    static let webStoragePrefix = "security-sdk/"


    var hasNativeLogin: Bool {
        !(nativeJar?["sessionid"] ?? "").isEmpty && !(nativeTicket ?? Data()).isEmpty && !(nativeKey ?? "").isEmpty
    }


    static func filterWebStorage(_ raw: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in raw where k.hasPrefix(webStoragePrefix) {
            if let s = v as? String { out[k] = s }
        }
        return out
    }


    func merging(newer: DYAccountLoginExtras) -> DYAccountLoginExtras {
        var out = self
        if !newer.webStorage.isEmpty { out.webStorage = newer.webStorage }
        if newer.hasNativeLogin {
            out.nativeJar = newer.nativeJar
            out.nativeTicket = newer.nativeTicket
            out.nativeKey = newer.nativeKey
        }
        return out
    }


    var logSummary: String {
        let joined = webStorage.keys.sorted().map { "\($0)=\(webStorage[$0] ?? "")" }.joined(separator: "&")
        return "web=\(webStorage.count) wh=\(Self.h8(joined)) native=\(hasNativeLogin ? 1 : 0)"
    }

    static func h8(_ s: String) -> String {
        guard !s.isEmpty else { return "-" }
        var h: UInt32 = 0x811c9dc5
        for b in s.utf8 { h ^= UInt32(b); h = h &* 16777619 }
        return String(format: "%08x", h)
    }
}


enum DYWebStorageScript {

    static let read = """
    const out = {};
    for (const k of Object.keys(localStorage)) if (k.startsWith('security-sdk/')) out[k] = localStorage.getItem(k);
    return out;
    """

    static let write = """
    for (const k of Object.keys(localStorage)) if (k.startsWith('security-sdk/')) localStorage.removeItem(k);
    for (const [k, v] of Object.entries(entries || {})) if (k.startsWith('security-sdk/') && typeof v === 'string') localStorage.setItem(k, v);
    return Object.keys(localStorage).filter(k => k.startsWith('security-sdk/')).length;
    """
}

#if DEBUG || ACCOUNT_SNAPSHOT_MAIN
enum DYAccountSnapshotTests {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ c: Bool, _ m: String) { if !c { failures.append(m) } }

        let raw: [String: Any] = ["security-sdk/s_sdk_crypt_sdk": "a", "security-sdk/s_sdk_cert_key": "b",
                                  "other_page_cache": "x", "security-sdk/bad": 3]
        let web = DYAccountLoginExtras.filterWebStorage(raw)
        check(web == ["security-sdk/s_sdk_crypt_sdk": "a", "security-sdk/s_sdk_cert_key": "b"], "只留 security-sdk/ 的字符串值")

        let native = DYAccountLoginExtras(webStorage: [:], nativeJar: ["sessionid": "s1", "ttwid": "t"],
                                          nativeTicket: Data("{\"ticket\":\"t\"}".utf8), nativeKey: "k")
        check(native.hasNativeLogin, "三样齐全才算原生登录")
        var partial = native; partial.nativeKey = nil
        check(!partial.hasNativeLogin, "缺私钥不算")
        var noSession = native; noSession.nativeJar = ["ttwid": "t"]
        check(!noSession.hasNativeLogin, "cookie 罐里没有 sessionid 不算")

        let old = DYAccountLoginExtras(webStorage: web, nativeJar: native.nativeJar, nativeTicket: native.nativeTicket, nativeKey: "k")
        let emptyRead = DYAccountLoginExtras()
        check(old.merging(newer: emptyRead) == old, "这次什么都没读到不能冲掉旧快照")
        let newerWeb = DYAccountLoginExtras(webStorage: ["security-sdk/s_sdk_crypt_sdk": "z"])
        let m1 = old.merging(newer: newerWeb)
        check(m1.webStorage == newerWeb.webStorage && m1.hasNativeLogin, "只读到网页部分时原生部分沿用")
        var newerNative = native; newerNative.nativeKey = "k2"
        let m2 = old.merging(newer: newerNative)
        check(m2.nativeKey == "k2" && m2.webStorage == web, "只读到原生部分时网页部分沿用")

        let coded = try? JSONDecoder().decode(DYAccountLoginExtras.self, from: JSONEncoder().encode(old))
        check(coded == old, "能存能读回")
        check(!old.logSummary.contains("a") || old.logSummary.hasPrefix("web=2"), "日志只有条数和哈希")
        check(!old.logSummary.contains("s1") && !old.logSummary.contains("crypt"), "日志不含原文和键名")
        check(DYAccountLoginExtras.h8("") == "-" && DYAccountLoginExtras.h8("abc").count == 8, "短哈希")

        check(DYWebStorageScript.read.contains("security-sdk/") && DYWebStorageScript.write.contains("removeItem"), "写之前先清掉上一个账号的键")
        return failures
    }
}
#endif

#if ACCOUNT_SNAPSHOT_MAIN
@main
struct DYAccountSnapshotMain {
    static func main() {
        let failures = DYAccountSnapshotTests.run()
        if failures.isEmpty { print("DYAccountSnapshotTests passed") }
        else { for f in failures { print("FAIL \(f)") }; exit(1) }
    }
}
#endif
