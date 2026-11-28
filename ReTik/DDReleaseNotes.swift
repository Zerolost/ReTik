




import SwiftUI

enum DDReleaseNotes {

    static let seenKey = "retik_whatsnew_seen_v1"

    static func sources(_ tag: String) -> [URL] {
        ["https://raw.githubusercontent.com/\(DDUpdateChecker.repo)/main/docs/releases/\(tag).md"].compactMap(URL.init(string:))
    }


    static func fetch(version: String) async -> String? {
        let tag = version.hasPrefix("v") ? version : "v\(version)"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.httpShouldSetCookies = false
        let session = URLSession(configuration: cfg)
        for url in sources(tag) {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.setValue("ReTik-iOS", forHTTPHeaderField: "User-Agent")
            guard let (d, r) = try? await session.data(for: req),
                  (r as? HTTPURLResponse)?.statusCode == 200,
                  let s = String(data: d, encoding: .utf8),
                  s.hasPrefix("#") else { continue }
            return s
        }
        return nil
    }


    static func pendingWhatsNew() -> String? {
        let cur = DDUpdateChecker.currentVersion
        let d = UserDefaults.standard
        #if DEBUG

        if let from = ProcessInfo.processInfo.environment["RETIK_WHATSNEW_FROM"], !from.isEmpty { d.set(from, forKey: seenKey) }
        #endif
        guard let seen = d.string(forKey: seenKey) else {
            d.set(cur, forKey: seenKey)
            return nil
        }
        return seen == cur ? nil : cur
    }

    static func markSeen(_ version: String) { UserDefaults.standard.set(version, forKey: seenKey) }



    enum Block: Hashable {
        case title(String), heading(String), sub(String), bullet(String), text(String)
    }

    static func parse(_ md: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() { if !para.isEmpty { out.append(.text(para.joined(separator: " "))); para.removeAll() } }
        for raw in md.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("### ") { flush(); out.append(.sub(String(line.dropFirst(4)))) }
            else if line.hasPrefix("## ") { flush(); out.append(.heading(String(line.dropFirst(3)))) }
            else if line.hasPrefix("# ") { flush(); out.append(.title(String(line.dropFirst(2)))) }
            else if line.hasPrefix("- ") || line.hasPrefix("* ") { flush(); out.append(.bullet(String(line.dropFirst(2)))) }
            else if line.hasPrefix("!["), line.hasSuffix(")") { continue }
            else { para.append(line) }
        }
        flush()
        return out
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}


struct DDReleaseNotesSheet: View {
    enum Mode: Equatable { case update(DDUpdate), whatsNew(String) }
    let mode: Mode
        @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var failed = false
    @State private var showLCSign = false

    private var version: String {
        switch mode { case .update(let u): u.version; case .whatsNew(let v): v }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if case .update = mode {
                        Text("新版本 \(version)（当前 \(DDUpdateChecker.currentVersion)）。在 LCSign 中导入并签名安装新版本。")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.bottom, 4)
                    }
                    if let text {
                        ForEach(Array(DDReleaseNotes.parse(text).enumerated()), id: \.offset) { _, b in
                            block(b)
                        }
                    } else if failed {
                        Text("更新说明暂时读不到。")
                            .foregroundStyle(.secondary)
                    } else {
                        HStack { Spacer(); ProgressView(); Spacer() }.padding(.top, 40)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 16)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color.ddBackground)
            .navigationTitle(mode == .whatsNew(version) ? "本次更新内容" : "有新版本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.accessibilityIdentifier("whatsnew.close")
                }
                if case .update = mode {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("在 LCSign 中更新") { showLCSign = true }.accessibilityIdentifier("whatsnew.update")
                    }
                }
            }
        }
        .sheet(isPresented: $showLCSign) {
            ReTikSafariView(url: DDUpdateChecker.updatePage).ignoresSafeArea()
        }
        .task {
            if text != nil { return }
            if let s = await DDReleaseNotes.fetch(version: version) { text = s } else { failed = true }
        }
    }

    @ViewBuilder private func block(_ b: DDReleaseNotes.Block) -> some View {
        switch b {
        case .title(let s):
            Text(DDReleaseNotes.inline(s)).font(.title3.weight(.bold)).padding(.bottom, 2)
        case .heading(let s):
            Text(DDReleaseNotes.inline(s)).font(.headline).padding(.top, 10)
        case .sub(let s):
            Text(DDReleaseNotes.inline(s)).font(.subheadline.weight(.semibold)).padding(.top, 4)
        case .bullet(let s):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(DDReleaseNotes.inline(s)).font(.body)
            }
        case .text(let s):
            Text(DDReleaseNotes.inline(s)).font(.body)
        }
    }
}


struct DDReleaseNotesModifier: ViewModifier {
    @State private var sheet: DDReleaseNotesSheet.Mode?

    func body(content: Content) -> some View {
        content
            .task {
                if let v = DDReleaseNotes.pendingWhatsNew() {

                    let ok = await DDReleaseNotes.fetch(version: v) != nil
                    DYLiveModel.log("DDWHATSNEW v=\(v) notes=\(ok ? 1 : 0)")
                    if ok { sheet = .whatsNew(v) }
                    return
                }
                if let u = await DDUpdateChecker.check() { sheet = .update(u) }
            }
            .sheet(item: Binding(get: { sheet.map(DDSheetBox.init) }, set: { if $0 == nil { closed() } })) { box in
                DDReleaseNotesSheet(mode: box.mode)
            }
    }

    private func closed() {
        switch sheet {
        case .update(let u)?: DDUpdateChecker.dismiss(u)
        case .whatsNew(let v)?: DDReleaseNotes.markSeen(v)
        case nil: break
        }
        sheet = nil
    }
}

private struct DDSheetBox: Identifiable {
    let mode: DDReleaseNotesSheet.Mode
    var id: String {
        switch mode { case .update(let u): "u" + u.version; case .whatsNew(let v): "w" + v }
    }
}
