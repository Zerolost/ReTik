

import CryptoKit
import SwiftUI

@MainActor
final class DYNativeChatModel: ObservableObject {
    @Published private(set) var messages: [DYIMMessage] = []
    @Published private(set) var loading = false
    @Published private(set) var loadingOlder = false
    @Published private(set) var hasMore = true
    @Published private(set) var senderAvatars: [UInt64: String] = [:]
    @Published private(set) var senderSecIDs: [UInt64: String] = [:]
    @Published private(set) var error: String?
    @Published private(set) var revision = 0
    private(set) var conversationID = ""
    private var conversation: DYIMConversation?
    private var activeBridge: DouyinBridge?
    private var oldestIndex: UInt64 = 0
    private var poller: Task<Void, Never>?
    private var generation = 0
    private var resolvingAvatarIDs = Set<UInt64>()
    private var resolvedAvatarIDs = Set<UInt64>()
    private var avatarResolutionTasks: [UInt64: Task<Void, Never>] = [:]

    private struct ChatBinding {
        let conversationID: String
        let generation: Int
        let bridge: DouyinBridge
    }

    var selfUID: UInt64 { DYNativeIM.shared.selfUID }

    private func currentBinding() -> ChatBinding? {
        guard !conversationID.isEmpty, let bridge = activeBridge else { return nil }
        return ChatBinding(conversationID: conversationID, generation: generation, bridge: bridge)
    }

    private func isCurrent(_ binding: ChatBinding) -> Bool {
        conversationID == binding.conversationID
            && generation == binding.generation
            && activeBridge === binding.bridge
    }

    private func resolveSenderAvatars(_ page: [DYIMMessage], conversation: DYIMConversation, binding: ChatBinding) {
        guard isCurrent(binding) else { return }
        let incoming = page.filter { $0.sender != selfUID && $0.sender > 0 }
        let participantSec = Dictionary(conversation.participants.map { ($0.uid, $0.sec) }, uniquingKeysWith: { first, _ in first })
        for message in incoming {
            let sec = message.secSender.isEmpty ? participantSec[message.sender] ?? "" : message.secSender
            if !sec.isEmpty { senderSecIDs[message.sender] = sec }
        }
        let people = Dictionary(incoming.compactMap { message -> (UInt64, String)? in
            let sec = message.secSender.isEmpty ? participantSec[message.sender] ?? "" : message.secSender
            return sec.isEmpty ? nil : (message.sender, sec)
        }, uniquingKeysWith: { first, _ in first })
        for uid in incoming.map(\.sender) {
            if let user = DYNativeIM.shared.cachedUser(uid: uid) {
                if !user.avatar.isEmpty { senderAvatars[uid] = user.avatar }
                if !user.sec.isEmpty { senderSecIDs[uid] = user.sec }
            }
        }
        for message in incoming where senderSecIDs[message.sender] == nil {
            if let sec = participantSec[message.sender], !sec.isEmpty { senderSecIDs[message.sender] = sec }
        }
        let missing = people.filter {
            senderAvatars[$0.key] == nil
                && !resolvingAvatarIDs.contains($0.key)
                && !resolvedAvatarIDs.contains($0.key)
        }
        guard !missing.isEmpty else { return }
        missing.keys.forEach {
            resolvingAvatarIDs.insert($0)
            resolvedAvatarIDs.insert($0)
        }
        let task = Task { [weak self, binding] in
            guard let self else { return }
            let users = await DYNativeIM.shared.users(missing.map { (uid: $0.key, sec: $0.value) }, bridge: binding.bridge)
            guard !Task.isCancelled, isCurrent(binding) else { return }
            for id in missing.keys {
                avatarResolutionTasks[id] = nil
                resolvingAvatarIDs.remove(id)
                if let avatar = users[String(id)]?.avatar, !avatar.isEmpty { senderAvatars[id] = avatar }
                if let sec = users[String(id)]?.sec, !sec.isEmpty { senderSecIDs[id] = sec }
            }
        }
        for id in missing.keys { avatarResolutionTasks[id] = task }
    }

    private func cancelAvatarResolution() {
        for task in avatarResolutionTasks.values { task.cancel() }
        avatarResolutionTasks.removeAll()
        resolvingAvatarIDs.removeAll()
    }


    func open(_ rowID: String, bridge: DouyinBridge) async {
        generation &+= 1
        let requestedGeneration = generation
        poller?.cancel(); poller = nil
        let id = rowID.hasPrefix("conversation:") ? String(rowID.dropFirst("conversation:".count)) : rowID
        let oldBridge = activeBridge
        let bridgeChanged = conversationID == id && oldBridge !== bridge
        activeBridge = bridge
        if conversationID != id || bridgeChanged {
            conversationID = id
            conversation = nil
            messages = DYNativeChatStore.load(id)
            senderAvatars = [:]
            senderSecIDs = [:]
            hasMore = true
            error = nil
            oldestIndex = 0
        }
        resolvingAvatarIDs.removeAll()
        resolvedAvatarIDs.removeAll()
        loadingOlder = false
        loading = messages.isEmpty
        await refreshLatest()
        guard !Task.isCancelled, generation == requestedGeneration, conversationID == id, activeBridge === bridge else { return }
        loading = false
        startPolling(id: id, generation: requestedGeneration, bridge: bridge)
    }

    func close() {
        generation &+= 1
        poller?.cancel(); poller = nil
        activeBridge = nil
        conversation = nil
        conversationID = ""
        messages = []
        senderAvatars = [:]
        senderSecIDs = [:]
        resolvingAvatarIDs.removeAll()
        resolvedAvatarIDs.removeAll()
        oldestIndex = 0
        hasMore = true
        loading = false
        loadingOlder = false
        error = nil
    }

    private func resolve(id: String, generation: Int, bridge: DouyinBridge) async throws -> DYIMConversation? {
        guard conversationID == id, self.generation == generation, activeBridge === bridge else { return nil }
        if let conversation { return conversation }
        let c = try await DYNativeIM.shared.conversation(id)
        guard !Task.isCancelled, conversationID == id, self.generation == generation, activeBridge === bridge else { return nil }
        conversation = c
        return c
    }


    func refreshLatest() async {
        let id = conversationID
        let requestedGeneration = generation
        guard !id.isEmpty, let requestedBridge = activeBridge else { return }
        do {
            guard let c = try await resolve(id: id, generation: requestedGeneration, bridge: requestedBridge) else {
                guard !Task.isCancelled, conversationID == id, generation == requestedGeneration, activeBridge === requestedBridge else { return }
                error = "找不到这个会话"
                return
            }
            let t0 = Date()
            let page = try await DYNativeIM.shared.messagePage(c, before: 0, limit: 30)
            guard !Task.isCancelled, conversationID == id, generation == requestedGeneration, activeBridge === requestedBridge else { return }
            merge(page.messages)
            if oldestIndex == 0 { oldestIndex = page.messages.map(\.index).min() ?? 0; hasMore = page.hasMore }
            resolveSenderAvatars(page.messages, conversation: c,
                                 binding: ChatBinding(conversationID: id, generation: requestedGeneration, bridge: requestedBridge))
            error = nil
            DYLiveModel.log("DDNATIVECHAT msgs conv=\(id.suffix(6)) n=\(page.messages.count) total=\(messages.count) ms=\(Int(Date().timeIntervalSince(t0) * 1000))")
        } catch {
            guard !Task.isCancelled, conversationID == id, generation == requestedGeneration, activeBridge === requestedBridge else { return }
            if messages.isEmpty { self.error = "聊天记录加载失败，请稍后重试" }
            DYLiveModel.log("DDNATIVECHAT msgs fail \(error.localizedDescription)")
        }
    }


    func loadOlder() async {
        guard hasMore, !loadingOlder, oldestIndex > 0, let c = conversation else { return }
        let id = conversationID
        let requestedGeneration = generation
        let requestedBridge = activeBridge
        guard let requestedBridge else { return }
        loadingOlder = true
        defer {
            if conversationID == id, generation == requestedGeneration, activeBridge === requestedBridge {
                loadingOlder = false
            }
        }
        do {
            let page = try await DYNativeIM.shared.messagePage(c, before: oldestIndex, limit: 30)
            guard !Task.isCancelled, conversationID == id, generation == requestedGeneration, activeBridge === requestedBridge else { return }
            merge(page.messages)
            let minIdx = page.messages.map(\.index).min() ?? 0
            hasMore = page.hasMore && minIdx > 0 && minIdx < oldestIndex
            if minIdx > 0 { oldestIndex = min(oldestIndex, minIdx) }
            DYLiveModel.log("DDNATIVECHAT older n=\(page.messages.count) more=\(hasMore)")
        } catch {
            DYLiveModel.log("DDNATIVECHAT older fail \(error.localizedDescription)")
        }
    }

    private func merge(_ incoming: [DYIMMessage]) {
        guard !incoming.isEmpty else { return }
        var byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for (k, local) in byID where local.serverID == 0 {
            if incoming.contains(where: { $0.serverID > 0 && $0.sender == local.sender && $0.text == local.text
                && Int64($0.createdMS) - Int64(local.createdMS) > -120_000 && Int64($0.createdMS) - Int64(local.createdMS) < 120_000 }) {
                byID[k] = nil
            }
        }
        for m in incoming where m.visible(to: selfUID) { byID[m.id] = m }
        let next = byID.values.sorted { ($0.createdMS, $0.index) < ($1.createdMS, $1.index) }
        if next != messages {
            messages = next
            revision += 1
            DYNativeChatStore.save(conversationID, Array(next.suffix(60)))
        }
    }


    func appendLocal(_ text: String) {
        let content = (try? JSONSerialization.data(withJSONObject: ["aweType": 700, "text": text]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? ""
        var m = DYIMMessage(serverID: 0, type: 7, sender: selfUID, createdMS: UInt64(Date().timeIntervalSince1970 * 1000), content: content)
        m.clientID = "local-" + UUID().uuidString
        m.status = -1
        messages.append(m)
        revision += 1
    }

    private func startPolling(id: String? = nil, generation: Int? = nil, bridge: DouyinBridge? = nil) {
        poller?.cancel()
        let expectedID = id ?? conversationID
        let expectedGeneration = generation ?? self.generation
        let expectedBridge = bridge ?? activeBridge
        poller = Task { [weak self] in
            var round = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(round < 6 ? 2 : 5)) } catch { return }
                guard let self, !Task.isCancelled,
                      self.conversationID == expectedID,
                      self.generation == expectedGeneration,
                      self.activeBridge === expectedBridge else { return }
                await self.refreshLatest()
                round += 1
            }
        }
    }

    func bumpPolling() {
        guard !conversationID.isEmpty, let bridge = activeBridge else { return }
        startPolling(id: conversationID, generation: generation, bridge: bridge)
    }
}


@MainActor
enum DYNativeChatStore {
    private struct Item: Codable { let s: UInt64; let t: Int; let u: UInt64; let c: UInt64; let b: String; let sec: String; let i: UInt64; let cid: String }
    private static func url(_ id: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("native-chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let scope = DYMessageCache.shared.accountScope.isEmpty ? "anon" : DYMessageCache.shared.accountScope
        let safe = (scope + "_" + id).replacingOccurrences(of: "[^A-Za-z0-9_]", with: "_", options: .regularExpression)
        return dir.appendingPathComponent(safe + ".json")
    }
    static func load(_ id: String) -> [DYIMMessage] {
        guard let d = try? Data(contentsOf: url(id)), let items = try? JSONDecoder().decode([Item].self, from: d) else { return [] }
        return items.map {
            var m = DYIMMessage(serverID: $0.s, type: $0.t, sender: $0.u, createdMS: $0.c, content: $0.b)
            m.secSender = $0.sec; m.index = $0.i; m.clientID = $0.cid
            return m
        }
    }
    static func save(_ id: String, _ list: [DYIMMessage]) {
        let items = list.filter { $0.serverID > 0 }.map { Item(s: $0.serverID, t: $0.type, u: $0.sender, c: $0.createdMS, b: $0.content, sec: $0.secSender, i: $0.index, cid: $0.clientID) }
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: url(id), options: .atomic) }
    }
}

struct DYNativeChatView: View {
    @ObservedObject var model: DYNativeChatModel
    let row: DYConversationRow
    let topInset: CGFloat
    let bottomInset: CGFloat
    var onVideo: (String) -> Void
    var onPhoto: ([URL], Int) -> Void

    var onPhotoData: (UIImage) -> Void = { _ in }
    var onProfile: ((UInt64, String) -> Void)?
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    if model.hasMore, !model.messages.isEmpty {
                        ProgressView()
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .onAppear { Task { await model.loadOlder() } }
                    }
                    ForEach(Array(model.messages.enumerated()), id: \.element.id) { i, m in
                        if showsTime(at: i) {
                            Text(DYNativeChatView.timeLabel(m.createdMS))
                                .font(.caption2).foregroundStyle(.secondary)
                                .padding(.top, 6)
                        }
                        bubbleRow(m).id(m.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.top, topInset)
            }

            .contentMargins(.bottom, bottomInset, for: .scrollContent)
            .contentMargins(.bottom, bottomInset, for: .scrollIndicators)

            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .overlay {
                if model.loading && model.messages.isEmpty {
                    ProgressView().tint(.primary)
                } else if let e = model.error, model.messages.isEmpty {
                    Text(e).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .onChange(of: model.messages.last?.id) { old, _ in

                if old == nil { proxy.scrollTo("bottom", anchor: .bottom) }
                else { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
                Task { try? await Task.sleep(for: .milliseconds(80)); proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .task(id: model.conversationID) {
                try? await Task.sleep(for: .milliseconds(120))
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: bottomInset) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .accessibilityIdentifier("douyin.messages.chat.native")
        .onChange(of: bottomInset, initial: true) { _, v in
            #if DEBUG
            DYLiveModel.log("DDNATIVECHAT inset bottom=\(Int(v)) top=\(Int(topInset))")
            #endif
        }
    }


    private func showsTime(at i: Int) -> Bool {
        guard i < model.messages.count else { return false }
        if i == 0 { return true }
        return model.messages[i].createdMS > model.messages[i - 1].createdMS + 5 * 60 * 1000
    }

    @ViewBuilder
    private func bubbleRow(_ m: DYIMMessage) -> some View {
        let mine = m.sender == model.selfUID && model.selfUID > 0
        if case .system(let t) = m.body {
            Text(t).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .top, spacing: 8) {
                if mine { Spacer(minLength: 48) } else { avatar(for: m).frame(width: 36, height: 36).clipped() }
                content(m, mine: mine)
                    .opacity(m.status == -1 ? 0.6 : 1)
                if mine { avatarMine } else { Spacer(minLength: 48) }
            }
        }
    }

    private func avatar(for message: DYIMMessage) -> some View {
        let avatarURL = model.senderAvatars[message.sender].flatMap(URL.init(string:))
        let senderName = DYNativeIM.shared.cachedUser(uid: message.sender)?.name
        return Button {
            if let sec = model.senderSecIDs[message.sender], !sec.isEmpty {
                onProfile?(message.sender, sec)
            }
        } label: {
            ZStack {
                CachedAsyncImage(url: avatarURL) { $0.resizable().scaledToFill() } placeholder: {
                    Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(.secondary)
                }
            }
            .frame(width: 36, height: 36)
            .fixedSize()
            .clipShape(.circle)
            .contentShape(.circle)
            .transaction { $0.animation = nil }
        }
        .frame(width: 36, height: 36)
        .fixedSize()
        .buttonStyle(.plain)
        .accessibilityLabel(senderName ?? "消息发送者")
    }

    private var avatarMine: some View {
        CachedAsyncImage(url: DYAccountStore.shared.accounts.first(where: { $0.id == DYAccountStore.shared.currentID })?.avatar.flatMap(URL.init(string:))) { $0.resizable().scaledToFill() } placeholder: {
            Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(.secondary)
        }
        .frame(width: 36, height: 36).clipShape(.circle)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func content(_ m: DYIMMessage, mine: Bool) -> some View {
        switch m.body {
        case .text(let t):
            Text(t)
                .font(.body)
                .foregroundStyle(mine ? Color.white : Color.primary)
                .textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(mine ? theme.accent.color(for: scheme) : Color(.secondarySystemBackground),
                            in: .rect(cornerRadius: 16))
        case .sticker(let url, let w, let h):
            media(url, w: w, h: h, maxSide: 120, corner: 0)
                .onTapGesture { if let url { onPhoto([url], 0) } }
        case .image(let url, let w, let h, let skey):
            if skey.isEmpty {
                media(url, w: w, h: h, maxSide: 200, corner: 12)
                    .onTapGesture { if let url { onPhoto([url], 0) } }
            } else {
                DYEncryptedImage(url: url, skey: skey, size: Self.fit(w: w, h: h, maxSide: 200), onOpen: onPhotoData)
            }
        case .video(let id, let cover, let title, let author, let w, let h):
            let size = Self.fit(w: w > 0 ? w : 9, h: h > 0 ? h : 16, maxSide: 220)
            Button { if !id.isEmpty { onVideo(id) } } label: {
                media(cover, w: w > 0 ? w : 9, h: h > 0 ? h : 16, maxSide: 220, corner: 12)
                    .overlay(alignment: .bottom) {
                        LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom)
                            .frame(height: size.height * 0.45)
                    }
                    .overlay(alignment: .bottomLeading) {
                        VStack(alignment: .leading, spacing: 2) {
                            if !title.isEmpty { Text(title).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading) }
                            if !author.isEmpty { Text("@" + author).font(.caption2).lineLimit(1).opacity(0.85) }
                        }
                        .foregroundStyle(.white)
                        .padding(8)
                        .frame(width: size.width, alignment: .leading)
                    }
                    .overlay {
                        Image(systemName: "play.fill").font(.title2).foregroundStyle(.white.opacity(0.9))
                    }
                    .frame(width: size.width, height: size.height)
                    .clipShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("视频 " + title)
        case .recalled:
            Text("消息已撤回").font(.caption).foregroundStyle(.secondary)
        case .system(let t):
            Text(t).font(.caption).foregroundStyle(.secondary)
        case .unsupported:
            Text("[暂不支持的消息类型，请到抖音查看]")
                .font(.footnote).foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 16))
        }
    }

    static func fit(w: Int, h: Int, maxSide: CGFloat) -> CGSize {
        let ratio = (w > 0 && h > 0) ? CGFloat(w) / CGFloat(h) : 1
        let r = min(max(ratio, 0.45), 2.2)
        return r >= 1 ? CGSize(width: maxSide, height: maxSide / r) : CGSize(width: maxSide * r, height: maxSide)
    }

    private func media(_ url: URL?, w: Int, h: Int, maxSide: CGFloat, corner: CGFloat) -> some View {
        let size = Self.fit(w: w, h: h, maxSide: maxSide)
        return CachedAsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: {
            Rectangle().fill(Color(.secondarySystemBackground))
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: corner))
    }

    static func timeLabel(_ ms: UInt64) -> String {
        let d = Date(timeIntervalSince1970: Double(ms) / 1000), cal = Calendar.current
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN")
        if cal.isDateInToday(d) { f.dateFormat = "HH:mm" }
        else if cal.isDateInYesterday(d) { f.dateFormat = "昨天 HH:mm" }
        else if cal.component(.year, from: d) == cal.component(.year, from: Date()) { f.dateFormat = "M月d日 HH:mm" }
        else { f.dateFormat = "yyyy年M月d日 HH:mm" }
        return f.string(from: d)
    }
}




struct DYEncryptedImage: View {
    let url: URL?
    let skey: String
    let size: CGSize
    var onOpen: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(Color(.secondarySystemBackground))
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else if failed {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 12))
        .contentShape(.rect)
        .onTapGesture { if let image { onOpen(image) } }
        .task(id: url) { await load() }
        .accessibilityLabel("图片")
    }

    private func load() async {
        guard let url else { failed = true; return }
        if let hit = DYEncryptedImageCache.get(url) { image = hit; return }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, _) = try await DYBoundedImageData.data(for: request, maxBytes: DYEncryptedImageCache.responseLimit)
            try Task.checkCancellation()
            guard let plain = DYEncryptedImageCache.decrypt(data, hexKey: skey), let img = UIImage(data: plain) else {
                DYLiveModel.log("DDNATIVECHAT img decrypt fail bytes=\(data.count)")
                failed = true; return
            }
            DYEncryptedImageCache.put(url, plain, img)
            image = img
        } catch { failed = true }
    }
}

enum DYEncryptedImageCache {
    private static let diskLimit = 64 * 1024 * 1024
    static let responseLimit = 24 * 1024 * 1024
    private static let mem: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private static let io = DispatchQueue(label: "native-chat-image-cache", qos: .utility)
    private static func file(_ url: URL) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("native-chat-img", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data((url.host ?? "") .utf8) + Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(key)
    }
    static func get(_ url: URL) -> UIImage? {
        if let m = mem.object(forKey: url as NSURL) { return m }
        let path = file(url)
        guard let d = DYBoundedImageData.cachedData(at: path, maxBytes: responseLimit), let img = UIImage(data: d) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.path)
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        mem.setObject(img, forKey: url as NSURL, cost: cost)
        return img
    }
    static func put(_ url: URL, _ data: Data, _ img: UIImage) {
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        mem.setObject(img, forKey: url as NSURL, cost: cost)
        let target = file(url)
        let directory = target.deletingLastPathComponent()
        io.async {
            try? data.write(to: target, options: .atomic)
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
            var entries: [(URL, Int, Date)] = []
            var total = 0
            for file in files {
                guard let values = try? file.resourceValues(forKeys: Set(keys)), let size = values.fileSize else { continue }
                entries.append((file, size, values.contentModificationDate ?? .distantPast))
                total += size
            }
            if total > diskLimit {
                let targetSize = diskLimit * 4 / 5
                for entry in entries.sorted(by: { $0.2 < $1.2 }) where total > targetSize {
                    try? FileManager.default.removeItem(at: entry.0)
                    total -= entry.1
                }
            }
        }
    }
    static func decrypt(_ data: Data, hexKey: String) -> Data? {
        var key = Data()
        var idx = hexKey.startIndex
        while idx < hexKey.endIndex, let next = hexKey.index(idx, offsetBy: 2, limitedBy: hexKey.endIndex) {
            guard let b = UInt8(hexKey[idx..<next], radix: 16) else { return nil }
            key.append(b); idx = next
        }
        guard [16, 24, 32].contains(key.count), data.count > 28,
              let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: key))
    }
}
