import Foundation

enum DDUpdateSigner: String {
    case lcSign
    case enSign
}

enum DDUpdateLink {
    static func ipaURL(for version: String, repo: String) -> URL {
        URL(string: "https://github.com/\(repo)/releases/download/v\(version)/ReTik.ipa")!
    }

    static func latestIPAURL(repo: String) -> URL {
        URL(string: "https://github.com/\(repo)/releases/latest/download/ReTik.ipa")!
    }

    private static let queryValueCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    static func url(for signer: DDUpdateSigner, ipaURL: URL) -> URL {
        switch signer {
        case .lcSign: lcSignImportURL(for: ipaURL)
        case .enSign: enSignInstallURL(for: ipaURL)
        }
    }

    static func lcSignImportURL(for ipaURL: URL) -> URL {
        let encodedIPA = ipaURL.absoluteString.addingPercentEncoding(withAllowedCharacters: queryValueCharacters)!
        return URL(string: "loadcontroller://import?url=\(encodedIPA)&name=ReTik.ipa")!
    }

    static func enSignInstallURL(for ipaURL: URL) -> URL {
        URL(string: "enq-app://install/\(ipaURL.absoluteString)")!
    }
}
