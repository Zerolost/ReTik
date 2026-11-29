




import Foundation
import UIKit

struct DDUpdate: Equatable {
    let version: String
    let tag: String
    var ipaURL: URL { DDUpdateChecker.ipaURL(for: version) }
    var pageURL: URL { DDUpdateChecker.lcSignImportURL(for: ipaURL) }
}

enum DDUpdateChecker {
    static let repo = "Zerolost/ReTik"

    static let dismissedKey = "retik_dismissed_update_v1"

    static func ipaURL(for version: String) -> URL {
        DDUpdateLink.ipaURL(for: version, repo: repo)
    }

    static var latestIPAURL: URL {
        DDUpdateLink.latestIPAURL(repo: repo)
    }

    static func lcSignImportURL(for ipa: URL) -> URL {
        DDUpdateLink.url(for: .lcSign, ipaURL: ipa)
    }

    @MainActor
    static func open(_ signer: DDUpdateSigner, ipaURL: URL) {
        let importURL = DDUpdateLink.url(for: signer, ipaURL: ipaURL)
        UIApplication.shared.open(importURL) { opened in
            if !opened { UIApplication.shared.open(ipaURL) }
        }
    }

    @MainActor
    static func download(_ ipaURL: URL) {
        UIApplication.shared.open(ipaURL)
    }

    static var repoURL: URL { URL(string: "https://github.com/\(repo)")! }

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0"
    }

    static var dismissedVersion: String {
        get { UserDefaults.standard.string(forKey: dismissedKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: dismissedKey) }
    }


    static func latest() async -> DDUpdate? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_FAKEUPDATE"] == "1" { return DDUpdate(version: "9.9.9", tag: "v9.9.9") }
        #endif
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 12
        cfg.httpShouldSetCookies = false
        let session = URLSession(configuration: cfg)
        guard let url = URL(string: "https://github.com/\(repo)/releases/latest") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("ReTik-iOS", forHTTPHeaderField: "User-Agent")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let final = http.url else { return nil }
        return parse(final)
    }

    static func parseSource(_ data: Data) -> DDUpdate? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let apps = obj["apps"] as? [[String: Any]],
              let ver = apps.first?["version"] as? String,
              ver.first?.isNumber == true else { return nil }
        return DDUpdate(version: ver, tag: "v" + ver)
    }


    static func parse(_ final: URL) -> DDUpdate? {
        let comps = final.pathComponents
        guard let idx = comps.firstIndex(of: "tag"), idx + 1 < comps.count else { return nil }
        let tag = comps[idx + 1]
        let ver = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard !ver.isEmpty, ver.first?.isNumber == true else { return nil }
        return DDUpdate(version: ver, tag: tag)
    }


    static func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            s.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let a = parts(remote), b = parts(local)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }


    static func check() async -> DDUpdate? {
        guard let remote = await latest() else { return nil }
        guard isNewer(remote.version, than: currentVersion) else { return nil }
        guard dismissedVersion != remote.version else { return nil }
        return remote
    }

    static func dismiss(_ update: DDUpdate) { dismissedVersion = update.version }

    @MainActor
    static func open(_ update: DDUpdate) {
        open(.lcSign, ipaURL: update.ipaURL)
    }
}
