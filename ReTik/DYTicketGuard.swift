


import CryptoKit
import Foundation
import WebKit

struct DYTicketBundle: Equatable {
    let ticket: String
    let tsSign: String
    let privatePEM: String

    let publicPoint: String

    let ecdhKey: String?
}

enum DYTicketGuard {

    static func bundle(webProtect: String?, cryptSDK: String?) -> DYTicketBundle? {
        func inner(_ raw: String?) -> [String: Any]? {
            guard let raw, let d = raw.data(using: .utf8),
                  let outer = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            if let s = outer["data"] as? String, let d2 = s.data(using: .utf8) {
                return try? JSONSerialization.jsonObject(with: d2) as? [String: Any]
            }
            return outer["data"] as? [String: Any] ?? outer
        }
        guard let wp = inner(webProtect), let ticket = wp["ticket"] as? String, !ticket.isEmpty,
              let ts = wp["ts_sign"] as? String, !ts.isEmpty else { return nil }
        let cs = inner(cryptSDK)
        guard let pem = (wp["private_key"] as? String) ?? (cs?["ec_privateKey"] as? String), !pem.isEmpty,
              let key = privateKey(pem) else { return nil }
        return DYTicketBundle(ticket: ticket, tsSign: ts, privatePEM: pem,
                              publicPoint: key.publicKey.x963Representation.base64EncodedString(),
                              ecdhKey: (wp["ecdh_key"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }



    static func privateKey(_ pem: String) -> P256.Signing.PrivateKey? {
        if let k = try? P256.Signing.PrivateKey(pemRepresentation: pem) { return k }
        let b64 = pem.replacingOccurrences(of: #"-----[^-]+-----"#, with: "", options: .regularExpression)
            .components(separatedBy: .whitespacesAndNewlines).joined()
        guard let der = Data(base64Encoded: b64) else { return nil }
        return try? P256.Signing.PrivateKey(derRepresentation: der)
    }





    static func headers(_ b: DYTicketBundle, path: String, now: Int = Int(Date().timeIntervalSince1970)) -> [String: String]? {
        guard let kb64 = b.ecdhKey, let kd = Data(base64Encoded: kb64), kd.count == 32 else { return nil }
        let payload = "ticket=\(b.ticket)&path=\(path)&timestamp=\(now)"
        let mac = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: SymmetricKey(data: kd))
        let sig = Data(mac).base64EncodedString()

        let client = "{\"ts_sign\":\"\(b.tsSign)\",\"req_content\":\"ticket,path,timestamp\",\"req_sign\":\"\(sig)\",\"timestamp\":\(now),\"t_trust\":1}"
        return [
            "bd-ticket-guard-ree-public-key": b.publicPoint,
            "bd-ticket-guard-version": "2",
            "bd-ticket-guard-web-version": b.tsSign.hasPrefix("ts.1") ? "1" : "2",
            "bd-ticket-guard-web-sign-type": "1",
            "bd-ticket-guard-client-data": Data(client.utf8).base64EncodedString(),
        ]
    }
}



@MainActor
enum DYSigning {
    static func headers(path: String, web: WKWebView?) async -> [String: String]? {
        if DYNativeTicket.hasTicket {
            if let h = DYNativeTicket.headers(path: path) {
                DYLiveModel.log("DDSIGN pick=native-ecdsa path=\(path)")
                return h
            }
            DYLiveModel.log("DDSIGN native-ticket-unusable reason=\(DYNativeTicket.debugWhy)")
        }
        guard let b = await DYTicketStore.load(from: web) else { return nil }
        if let h = DYTicketGuard.headers(b, path: path) {
            DYLiveModel.log("DDSIGN pick=web-hmac path=\(path)")
            return h
        }
        return nil
    }
}


@MainActor
enum DYTicketStore {
    private static var cached: (at: Date, bundle: DYTicketBundle?)?
    static func invalidate() { cached = nil }


    static func load(from web: WKWebView?) async -> DYTicketBundle? {
        if let c = cached, Date().timeIntervalSince(c.at) < 60, c.bundle != nil { return c.bundle }
        guard let web, web.url?.host == "www.douyin.com" else {
            DYLiveModel.log("DDNATIVE ticket no-page host=\(web?.url?.host ?? "nil")")
            return cached?.bundle
        }
        let js = "[localStorage.getItem('security-sdk/s_sdk_sign_data_key/web_protect'), localStorage.getItem('security-sdk/s_sdk_crypt_sdk')]"
        let r = try? await web.evaluateJavaScript(js) as? [Any]
        let wp = r?.first as? String
        let cs = (r?.count ?? 0) > 1 ? r?[1] as? String : nil
        let b = DYTicketGuard.bundle(webProtect: wp, cryptSDK: cs)
        cached = (Date(), b)

        DYLiveModel.log("DDNATIVE ticket loaded=\(b != nil) wp=\(wp?.count ?? -1) cs=\(cs?.count ?? -1) host=\(web.url?.host ?? "-")")
        return b
    }
}
