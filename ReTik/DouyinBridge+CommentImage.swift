import Foundation
import ImageIO
import UIKit




struct DYCommentImageDraft: Equatable {
    let data: Data
    let fileName: String
    let measured: DYImageXUploadResult
    let preview: UIImage
}

enum DYCommentImagePrep {

    static let maxEdge = 10_000

    static let reencodeEdge = 2_560


    nonisolated static func prepare(_ raw: Data) -> DYCommentImageDraft? {
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, pw > 0, ph > 0
        else { return nil }
        func thumb(_ edge: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
            ] as CFDictionary)
        }
        guard let small = thumb(240) else { return nil }
        let preview = UIImage(cgImage: small)
        let type = (CGImageSourceGetType(src) as String?) ?? ""
        let passthrough: [String: String] = ["public.jpeg": "jpeg", "public.png": "png"]
        if let format = passthrough[type], raw.count <= DYImageXRequests.maxBytes, max(pw, ph) <= maxEdge {
            return DYCommentImageDraft(data: raw, fileName: "comment." + (format == "jpeg" ? "jpg" : "png"),
                                       measured: DYImageXUploadResult(uri: "", width: pw, height: ph, format: format), preview: preview)
        }
        for (edge, quality) in [(reencodeEdge, 0.85), (reencodeEdge, 0.6), (1_600, 0.7)] as [(Int, CGFloat)] {
            guard let cg = thumb(edge), let data = UIImage(cgImage: cg).jpegData(compressionQuality: quality) else { continue }
            if data.count <= DYImageXRequests.maxBytes {
                return DYCommentImageDraft(data: data, fileName: "comment.jpg",
                                           measured: DYImageXUploadResult(uri: "", width: cg.width, height: cg.height, format: "jpeg"),
                                           preview: preview)
            }
        }
        return nil
    }
}

private struct DYUploadAuthResp: Decodable {
    let status: Int
    let code: Int?
    let msg: String?
    let ak: String?
    let sk: String?
    let token: String?
    let sid: String?
    let now: Double?
}

extension DouyinBridge {

    func commentUploadCredential() async throws -> DYImageXCredential {
        let d = try await call(Self.commentUploadAuthJS, args: [:], attempts: 1)
        let r = try JSONDecoder().decode(DYUploadAuthResp.self, from: d)
        if r.code == 8 { throw DYError.bad("抖音未登录：登录后才能发图片评论") }
        guard r.status == 200 else { throw DYError.blocked(r.msg ?? "HTTP \(r.status)") }
        guard (r.code ?? -1) == 0,
              let ak = r.ak, !ak.isEmpty, let sk = r.sk, !sk.isEmpty,
              let token = r.token, !token.isEmpty, let sid = r.sid, !sid.isEmpty
        else { throw DYError.bad(r.msg?.isEmpty == false ? r.msg! : "抖音没给图片上传凭证（\(r.code ?? -1)）") }
        return DYImageXCredential(accessKeyID: ak, secretAccessKey: sk, sessionToken: token, serviceID: sid,
                                  serverTime: r.now.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
    }



    func uploadCommentImage(_ data: Data, fileName: String, measured: DYImageXUploadResult? = nil) async throws -> DYImageXUploadResult {
        guard data.count <= DYImageXRequests.maxBytes else { throw DYImageXError.tooLarge }
        let me = try await selfProfile()
        let cred = try await commentUploadCredential()
        return try await DYImageXUploader.upload(data, fileName: fileName, userID: me.uid, cred: cred,
                                                 measured: measured, userAgent: DouyinWeb.userAgent)
    }

    static let commentUploadAuthJS = #"""
    const r = await req('GET', '/aweme/v1/web/comment/upload/auth/?' + q({ content_type: '0' }));
    const d = parse(r.t) || {};
    return JSON.stringify({ status: r.s, code: d.status_code ?? null, msg: d.status_msg || null,
      ak: d.access_key || null, sk: d.secret_key || null, token: d.session_token || null,
      sid: d.service_id ? String(d.service_id) : null, now: Number(d.current_time) || 0 });
    """#
}
