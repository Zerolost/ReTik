import SwiftUI
import AVFoundation

struct DYOfflinePlaybackContext {
    let id: String
    let localOnly: Bool
    let position: Int?
    let total: Int
    let onFailure: () -> Void
    var inLibrary = false
    var onFinished: (() -> Bool)? = nil
    var onPositionUpdate: ((Double) -> Void)? = nil
    var onlineActionsAllowed = true

    func localURL() -> URL? {
        inLibrary ? DYOfflineVideoStore.localURL(id) : DYVideoCache.localURL(id)
    }
}






@MainActor
protocol DYRecommendFeedHost: View {
    var bridge: DouyinBridge { get }
    var feed: DYFeedModel { get }
    var preloader: DYPreloader { get }
    var tab: DYTab { get nonmutating set }
    var currentID: String? { get nonmutating set }
    var scrollID: String? { get nonmutating set }
    var resume: [String: Double] { get nonmutating set }
    var userScrolling: Bool { get nonmutating set }
    var scrollEndTask: Task<Void, Never>? { get nonmutating set }
    var initialized: Bool { get nonmutating set }
    var refreshing: Bool { get nonmutating set }
    var lastFeedPull: Date { get nonmutating set }
    var showComments: Bool { get nonmutating set }
    var noticeUnread: Int { get nonmutating set }
    var searchSession: DYSearchSession? { get nonmutating set }
}

@MainActor
extension DYRecommendFeedHost {




    func tapChannel(_ target: DYTab, switchTab: (DYTab) -> Void) {
        DYLiveModel.log("DDTAB tap target=\(target) from=\(tab)")
        if target == .recommend, tab == .recommend {
            DYLiveModel.log("DDREFRESH tap selected recommend")
            #if DEBUG
            DYRefreshProbe.shared.count += 1
            #endif

            if !feed.offlinePlayback { feed.showRefreshingToast() }
            Task { await refreshRecommendations() }
        } else {
            switchTab(target)
        }
    }

    var currentIndex: Int? { currentID.flatMap { id in feed.items.firstIndex { $0.id == id } } }
    var current: DYAweme? { currentIndex.map { feed.items[$0] } }


    func pageBy(_ step: Int) {
        guard tab == .recommend, let i = currentIndex else { return }
        let j = i + step
        guard feed.items.indices.contains(j) else { return }
        DYLiveModel.log("DDTOUCHPAD page \(step > 0 ? "next" : "prev")")
        advance(from: feed.items[i].id, to: feed.items[j].id)
    }


    func advance(from: String, to: String) {
        if !DYPagerAdvance.request(from: from, to: to) { withAnimation { currentID = to } }
    }

    func applyHashtagFilter() async {
        let previousID = currentID
        currentID = feed.applyHashtagFilter(currentID: currentID)
        if previousID != currentID {
            scrollEndTask?.cancel()
            userScrolling = false
            showComments = false
            scrollID = currentID
            preloader.clear()
        }
        saveSession()
        guard initialized else { return }
        while feed.loading {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !Task.isCancelled else { return }
        if feed.items.isEmpty { await feed.loadMore(bridge) }
        guard !Task.isCancelled else { return }
        if currentID == nil { currentID = feed.items.first?.id; scrollID = currentID }
        focusCurrent()
        saveSession()
    }


    func dislike(_ id: String) {
        guard let i = feed.items.firstIndex(where: { $0.id == id }) else { return }
        let next = i + 1 < feed.items.count ? feed.items[i + 1].id : (i > 0 ? feed.items[i - 1].id : nil)
        scrollEndTask?.cancel(); userScrolling = false
        showComments = false
        if currentID == id { currentID = next; scrollID = next }
        feed.items.remove(at: i)
        resume[id] = nil
        saveSession()
        showToast("将减少此类推荐")
        Task {
            await DYVideoCache.shared.markWatched(id)
            do {
                switch try await bridge.dislike(id) {
                case .ok: break
                case .notLoggedIn: showToast("抖音未登录，「不感兴趣」没同步到账号")
                case .failed(let why): showToast("「不感兴趣」同步失败：\(why)")
                }
            } catch {
                showToast("「不感兴趣」同步失败：\(error.localizedDescription)")
            }
        }
        if next == nil { Task { await feed.loadMore(bridge); currentID = feed.items.first?.id; scrollID = currentID } }
    }




    func feedGrew() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_HASHTAG_FIXTURE"] == "1" { return }
        #endif
        guard initialized, !refreshing, !feed.offlinePlayback, tab == .recommend,
              let first = feed.items.first else { return }
        if currentID == nil {
            currentID = first.id
            scrollID = first.id
        } else if let i = currentIndex {
            preloader.update(feed.items, current: i)
        }
    }

    func offlineCandidates(_ requestedCount: Int) async throws -> [DYAweme] {
        let count = min(max(0, requestedCount), DYOfflineDownloads.maximumCount)
        guard count > 0 else { return [] }
        let saved = await DYVideoCache.shared.offlineItems()
        var seen = Set(saved.map(\.id))
        var result: [DYAweme] = []
        func add(_ candidates: [DYAweme]) {
            for item in feed.allowedRecommendations(candidates) where result.count < count {
                guard item.images.isEmpty, item.duration.isFinite, item.duration > 0,
                      let playback = item.play.flatMap(URL.init(string:)),
                      let scheme = playback.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      seen.insert(item.id).inserted else { continue }
                result.append(item)
            }
        }
        add(Array(feed.items.dropFirst((currentIndex ?? -1) + 1)) + feed.pool)
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_HASHTAG_FIXTURE"] == "1" { return result }
        #endif
        var pagesWithoutCandidates = 0
        for _ in 0..<max(4, (count + 4) / 5) {
            guard result.count < count else { break }
            try Task.checkCancellation()
            do {
                let page = try await bridge.fetchFeed()
                try Task.checkCancellation()
                let previousCount = result.count
                add(page.items)
                pagesWithoutCandidates = result.count == previousCount ? pagesWithoutCandidates + 1 : 0
                if !page.hasMore || page.items.isEmpty || pagesWithoutCandidates >= 3 { break }
            } catch {
                try Task.checkCancellation()
                if result.isEmpty { throw error }
                break
            }
        }
        return result
    }

    func refreshOfflineQueueIfNeeded() async {
        guard feed.offlinePlayback, DYOfflineDownloads.shared.isOffline else { return }
        await updateOfflineFeed(true, refresh: true)
    }

    func offlinePlaybackContext(for item: DYAweme) -> DYOfflinePlaybackContext {
        let ids: [String]
        if feed.offlinePlayback || feed.onlineContinuationID == item.id {
            ids = feed.savedOfflineIDs.contains(item.id) ? feed.savedOfflineIDs : feed.automaticOfflineIDs
        } else {
            ids = []
        }
        return DYOfflinePlaybackContext(id: item.id, localOnly: feed.offlinePlayback,
            position: ids.firstIndex(of: item.id).map { $0 + 1 }, total: ids.count,
            onFailure: { Task { await recommendationPlaybackFailed(item.id) } },
            onFinished: { offlineVideoFinished(item.id) })
    }

    func updateOfflineFeed(_ offline: Bool, refresh: Bool = false) async {
        let connectivity = DYOfflineDownloads.shared
        guard offline == connectivity.isOffline else { return }
        let pathChanged = feed.pathIsOffline != offline
        feed.pathIsOffline = offline
        if !offline {
            guard feed.offlinePlayback, pathChanged || refresh else { return }
            await resumeOnlineRecommendations()
            if feed.offlinePlayback { scheduleOnlineRecovery() }
            return
        }

        if pathChanged {
            feed.onlineRecoveryTask?.cancel()
            feed.onlineRecoveryTask = nil
            feed.offlineEpoch += 1
        }
        if feed.offlinePlayback, !refresh { return }
        let epoch = feed.offlineEpoch
        let local = await DYVideoCache.shared.offlinePlaybackItems()
        guard !Task.isCancelled, connectivity.isOffline, epoch == feed.offlineEpoch else { return }
        setOfflineFeed(saved: local.saved, automatic: local.automatic, fallback: false)
    }

    private func recommendationPlaybackFailed(_ id: String) async {
        guard tab == .recommend, currentID == id, DDPlayback.shared.appIsActive,
              !DDPlayback.shared.coverHold, !feed.failedRecommendationIDs.contains(id) else { return }
        if continueOnlineAfterOfflineVideo(id) { return }
        let local = await DYVideoCache.shared.offlinePlaybackItems()
        guard !Task.isCancelled, tab == .recommend, currentID == id, DDPlayback.shared.appIsActive,
              !DDPlayback.shared.coverHold, feed.failedRecommendationIDs.insert(id).inserted else { return }
        feed.finishedOfflineID = id

        if feed.offlinePlayback, let index = currentIndex {
            if let next = nextOfflineRecommendation(after: index) {
                advance(from: id, to: next.id)
                return
            }
        } else if setOfflineFeed(saved: local.saved, automatic: local.automatic, fallback: true) {
            DYLiveModel.log("DDOFFLINE fallback failed=\(id) next=\(currentID ?? "-")")
            if !DYOfflineDownloads.shared.isOffline { scheduleOnlineRecovery() }
            return
        }
        showToast("视频加载失败，暂无其他可播放的离线视频")
    }

    private func nextOfflineRecommendation(after index: Int) -> DYAweme? {
        feed.items.dropFirst(index + 1).first {
            !feed.failedRecommendationIDs.contains($0.id) && DYVideoCache.localURL($0.id) != nil
        }
    }

    @discardableResult
    private func setOfflineFeed(saved: [DYAweme], automatic: [DYAweme], fallback: Bool) -> Bool {
        let previous = currentID
        var ids = Set<String>()
        let videos = feed.allowedRecommendations(fallback ? automatic + saved : saved + automatic)
            .filter {
                $0.images.isEmpty && !feed.failedRecommendationIDs.contains($0.id) &&
                    DYVideoCache.localURL($0.id) != nil && ids.insert($0.id).inserted
            }
        if fallback, videos.isEmpty { return false }

        let savedIDs = Set(saved.map(\.id))
        feed.savedOfflineIDs = saved.map(\.id)
        feed.automaticOfflineIDs = videos.map(\.id).filter { !savedIDs.contains($0) }
        scrollEndTask?.cancel()
        preloader.clear()
        userScrolling = false
        if previous.map({ ids.contains($0) }) != true { showComments = false }
        if !feed.offlinePlayback { feed.offlineEpoch += 1 }
        feed.offlinePlayback = true
        feed.error = videos.isEmpty ? "没有可播放的离线视频" : nil
        feed.pool = []
        feed.items = videos
        currentID = previous.flatMap { ids.contains($0) ? $0 : nil } ?? videos.first?.id
        scrollID = currentID
        focusCurrent()
        return true
    }

    private func scheduleOnlineRecovery() {
        guard feed.onlineRecoveryTask == nil else { return }
        feed.onlineRecoveryTask = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            await resumeOnlineRecommendations()
            if !Task.isCancelled { feed.onlineRecoveryTask = nil }
        }
    }

    private func resumeOnlineRecommendations() async {
        let epoch = feed.offlineEpoch
        guard !DYOfflineDownloads.shared.isOffline, feed.offlinePlayback,
              feed.recoveringOnlineEpoch != epoch else { return }
        feed.recoveringOnlineEpoch = epoch
        defer {
            if feed.recoveringOnlineEpoch == epoch { feed.recoveringOnlineEpoch = nil }
        }
        guard let replacement = try? await feed.prepareRefresh(bridge, excludingCurrentItems: false),
              epoch == feed.offlineEpoch, !DYOfflineDownloads.shared.isOffline,
              feed.offlinePlayback else { return }
        let currentLocalVideo = current.flatMap { item in
            feed.finishedOfflineID != item.id && DYVideoCache.localURL(item.id) != nil ? item : nil
        }
        let consumed = Set(feed.items.prefix((currentIndex ?? -1) + 1).map(\.id))
        guard let first = feed.recoverOnline(with: replacement, keeping: currentLocalVideo, excluding: consumed) else { return }
        preloader.clear()
        if currentID != first.id {
            scrollEndTask?.cancel()
            userScrolling = false
            showComments = false
        }
        currentID = first.id
        if currentLocalVideo == nil { scrollID = currentID }
        feed.finishedOfflineID = nil
        feed.onlineContinuationID = currentLocalVideo?.id
        lastFeedPull = Date()
        focusCurrent()
        saveSession()
        DYLiveModel.log("DDOFFLINE online kept=\(currentLocalVideo?.id ?? "-") current=\(first.id)")
    }

    private func offlineVideoFinished(_ id: String) -> Bool {
        guard tab == .recommend, currentID == id else { return false }
        if feed.offlinePlayback {
            feed.finishedOfflineID = id
            return false
        }
        return continueOnlineAfterOfflineVideo(id)
    }

    private func continueOnlineAfterOfflineVideo(_ id: String) -> Bool {
        guard !feed.offlinePlayback, feed.onlineContinuationID == id,
              currentID == id, let index = currentIndex, index + 1 < feed.items.count else { return false }
        feed.onlineContinuationID = nil
        advance(from: id, to: feed.items[index + 1].id)
        return true
    }

    func focusCurrent() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_HASHTAG_FIXTURE"] == "1", !feed.offlinePlayback {
            if ProcessInfo.processInfo.environment["RETIK_OFFLINE_FIXTURE_URL"] != nil, let i = currentIndex {
                preloader.update(feed.items, current: i)
            }
            return
        }
        #endif
        guard !refreshing, let i = currentIndex else { return }
        preloader.update(feed.items, current: i, localOnly: feed.offlinePlayback)
        guard !feed.offlinePlayback else { DYFeedLiveWarm.shared.release(reason: "offline"); return }

        DYFeedLiveWarm.shared.update(current: feed.items[i], next: feed.items.indices.contains(i + 1) ? feed.items[i + 1] : nil)

        let curID = feed.items[i].id
        let ahead = Array(feed.items.dropFirst(i + 1))
        let regionIDs = ahead.prefix(2).filter {
            DYPublicationRegion.name(for: $0.publicationCityCode, country: $0.publicationCountry) == nil
        }.map(\.id)
        Task(priority: .utility) { await DYPublicationRegionClient.shared.prefetch(regionIDs) }
        let currentItem = feed.items[i]
        Task {
            await DYVideoCache.shared.markWatched(curID)
            await DYVideoCache.shared.focus(current: currentItem, ahead: ahead)
        }

        let want = max(6, min(DYVideoCache.limit, 60))



        let left = feed.items.count - i - 1
        if left < want, !feed.loading, Date().timeIntervalSince(lastFeedPull) > (left <= 3 ? 1.5 : 4) {
            lastFeedPull = Date()
            Task {
                await feed.loadMore(bridge)
                if !feed.offlinePlayback, let j = currentIndex {
                    preloader.update(feed.items, current: j)
                    await DYVideoCache.shared.focus(current: feed.items[j], ahead: Array(feed.items.dropFirst(j + 1)))
                    if feed.items.count - j - 1 < want { focusCurrent() }
                }
            }
        }
    }




    func refillIfStuck(reason: String) {
        guard initialized, !refreshing, !feed.offlinePlayback, !feed.loading else { return }
        let i = currentIndex ?? -1
        guard feed.items.count - i - 1 < 2, Date().timeIntervalSince(lastFeedPull) > 2 else { return }
        lastFeedPull = Date()
        DYLiveModel.log("DDREFILL reason=\(reason) n=\(feed.items.count) at=\(i)")
        Task {
            await feed.loadMore(bridge)
            guard !feed.offlinePlayback else { return }
            if currentID == nil { currentID = feed.items.first?.id; scrollID = currentID }
            focusCurrent()
            DYLiveModel.log("DDREFILL done n=\(feed.items.count)")
        }
    }

    func openSearch() {
        DYSearchSession.transition { showComments = false; searchSession = DYSearchSession() }
    }


    func playNext(after id: String) {
        guard currentID == id, let i = currentIndex else { return }
        if feed.offlinePlayback {
            if let next = nextOfflineRecommendation(after: i) {
                advance(from: id, to: next.id)
            } else {
                feed.finishedOfflineID = id
                showToast("离线视频已播完")
            }
        } else if i + 1 < feed.items.count {
            advance(from: id, to: feed.items[i + 1].id)
        } else {
            Task {
                await feed.loadMore(bridge)
                if currentID == id, let j = currentIndex, j + 1 < feed.items.count {
                    advance(from: id, to: feed.items[j + 1].id)
                }
            }
        }
    }

    func refreshNoticeUnread() async {
        guard let groups = try? await bridge.noticeCounts() else { return }
        noticeUnread = DYMessageCache.shared.maskedBadge(groups)
    }

    func reloadRecommendationsAfterLogin() {
        if !feed.offlinePlayback {
            preloader.clear()
            feed.reset()
            currentID = nil
        }
        bridge.reload()
        Task {
            if feed.offlinePlayback {
                await updateOfflineFeed(DYOfflineDownloads.shared.isOffline, refresh: true)
                return
            }
            await feed.loadMore(bridge)
            guard !feed.offlinePlayback, currentID == nil else { return }
            currentID = feed.items.first?.id
            focusCurrent()
        }
    }


    @MainActor func refreshRecommendations() async {
        if feed.offlinePlayback {
            feed.endRefreshingToast()
            await updateOfflineFeed(DYOfflineDownloads.shared.isOffline, refresh: true)
            return
        }

        feed.showRefreshingToast()
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false; feed.endRefreshingToast(); focusCurrent() }
        guard let replacement = try? await feed.prepareRefresh(bridge), !feed.offlinePlayback else { return }
        guard !replacement.items.isEmpty else {
            showToast(replacement.error ?? "暂时没有新的推荐，已保留当前视频")
            DYLiveModel.log("DDREFRESH failed kept=\(currentID ?? "-")")
            return
        }
        showComments = false
        scrollEndTask?.cancel(); userScrolling = false
        preloader.clear()
        feed.replaceRecommendations(with: replacement)
        resume = [:]
        currentID = feed.items.first?.id
        scrollID = currentID
        lastFeedPull = Date()
        saveSession()
        showToast("视频已刷新")
        DYLiveModel.log("DDREFRESH ok n=\(feed.items.count) first=\(currentID ?? "-")")
    }


    func remixUpcoming() {
        guard !feed.offlinePlayback, tab == .recommend || !feed.items.isEmpty else { return }
        let keepAll: Bool
        #if DEBUG

        keepAll = ProcessInfo.processInfo.environment["RETIK_PLAYBACK_FIXTURE"] == "1"
        #else
        keepAll = false
        #endif
        feed.remix(after: currentIndex, keepAll: keepAll)
        DYLiveModel.log("DDMIX remix wide=\(feed.screenWide) upcoming=\(feed.items.count - (currentIndex ?? -1) - 1)")
        if currentID == nil { currentID = feed.items.first?.id; scrollID = currentID }
        lastFeedPull = .distantPast
        focusCurrent()
    }


    func reportWatch(old: String?, new: String?) {
        if feed.finishedOfflineID == old { feed.finishedOfflineID = nil }
        if feed.onlineContinuationID == old { feed.onlineContinuationID = nil }
        guard !feed.offlinePlayback, let new, let item = feed.items.first(where: { $0.id == new }), item.live == nil else { return }

        DYSeenHistory.shared.mark(new)
        var seen = false
        if let old, let prev = feed.items.first(where: { $0.id == old }), prev.duration > 0,
           DDNowPlaying.id == old { seen = DDNowPlaying.time / prev.duration >= 0.95 }
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !feed.offlinePlayback, currentID == new else { return }
            await bridge.reportWatch(item, preID: old, preSeen: seen)
        }
    }

    func saveSession() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_HASHTAG_FIXTURE"] == "1" { return }
        #endif
        guard let id = currentID, feed.items.contains(where: { $0.id == id }) else { return }
        var positions = resume
        if DDNowPlaying.id == id, DDNowPlaying.time.isFinite {
            positions[id] = max(0, DDNowPlaying.time)
        }
        feed.noteCurrent(id, positions: positions)
        DYFeedSession(items: feed.items, currentID: id, positions: positions).saveInBackground()
    }

    func showToast(_ s: String) { feed.showToast(s) }


    func toggleCollect(_ id: String) { feed.toggleCollect(id, bridge: bridge) }



    func toggleLike(_ id: String, force: Bool?) { feed.toggleLike(id, force: force, bridge: bridge) }
}


struct DYOfflineLibraryScreen: View {
    let interactionBridge: DouyinBridge?
    let presentation: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var fallbackBridge: DouyinBridge?
    @State private var playback: DYListPlayback?
    @State private var initialized = false
    @State private var reloadRevision = 0

    var body: some View {
        Group {
            if let bridge = interactionBridge ?? fallbackBridge, let playback, !playback.items.isEmpty {
                DYListPlayer(bridge: bridge, title: "离线视频", playback: playback,
                             onAuthor: { _ in }, presentsAuthor: true, offlineLibrary: true)
            } else {
                Group {
                    if initialized {
                        ContentUnavailableView("暂无可播放的离线视频", systemImage: "airplane")
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { Color.black.ignoresSafeArea() }
                .overlay(alignment: .topLeading) {
                    Button("关闭离线视频", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .frame(width: 44, height: 44)
                        .accessibilityIdentifier("offline.library.close")
                        .padding(8)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onReceive(DYOfflineDownloads.shared.$storageRevision) { reloadRevision = $0 }
        .task(id: reloadRevision) { await reload() }
    }

    private func reload() async {
        let saved = await DYVideoCache.shared.offlineItems()
        guard !Task.isCancelled else { return }
        if let playback {
            playback.updateOfflineItems(saved)
        } else if !saved.isEmpty {
            if interactionBridge == nil { fallbackBridge = DouyinBridge() }
            let checkpoint = DYOfflineVideoStore.loadCheckpoint()
            let start = saved.firstIndex { $0.id == checkpoint?.id } ?? 0
            let state = DYListPlayback(items: saved, start: start)
            if let checkpoint, checkpoint.id == state.currentID {
                state.restoreOfflineCheckpoint(checkpoint)
            }
            DDPlayback.shared.beginOfflineLibrary(presentation)
            playback = state
        }
        initialized = true
    }
}

#if DEBUG

@MainActor
final class DYRefreshProbe: ObservableObject {
    static let shared = DYRefreshProbe()
    @Published var count = 0
}


struct DYRefreshProbeAnchor: View {
    @ObservedObject private var probe = DYRefreshProbe.shared
    var body: some View {
        Text("\(probe.count)").font(.caption2).opacity(0.01)
            .accessibilityIdentifier("douyin.refreshCount")
            .allowsHitTesting(false)
    }
}
#endif





enum DYFeedOrientation {
    static func playAreaIsWide(_ geo: GeometryProxy) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_FORCEWIDE"] == "1" { return true }
        #endif
        return DYVideoFit.feedPlaysLandscape(window: geo.size, halfFolded: DYDuoMetrics.foldIsActive(geo))
    }
}
