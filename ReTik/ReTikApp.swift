import SwiftUI
import UIKit
import AVFoundation



final class ReTikAppDelegate: NSObject, UIApplicationDelegate {
    func applicationWillResignActive(_ application: UIApplication) {
        DDPlayback.shared.pauseForInactivity()
    }
    func applicationDidEnterBackground(_ application: UIApplication) {
        DDPlayback.shared.pauseAll()
    }
    func applicationDidBecomeActive(_ application: UIApplication) {

        DDPlayback.shared.resumeAll()
    }

    #if DEBUG
    private let _launch = DDLaunch.t0
    #endif
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {

        DDAudioSessionGuard.install()
        #if DEBUG
        enum DYVideoCacheProbe {
            static func anyLocal() -> URL? {
                let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("dd-videos")
                return (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "mp4" }
            }
        }

        if ProcessInfo.processInfo.environment["RETIK_VLCDEINIT_TEST"] == "1", let f = DYVideoCacheProbe.anyLocal() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                var v: VLCPlayerController? = VLCPlayerController()
                let surface = UIView(frame: CGRect(x: 0, y: 0, width: 160, height: 90))
                UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(surface)
                v?.mediaPlayer.drawable = surface
                v?.play(url: f)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    let playing = v?.isPlaying ?? false
                    let t0 = Date()
                    v = nil
                    let ms = Int(Date().timeIntervalSince(t0) * 1000)
                    surface.removeFromSuperview()
                    DYLiveModel.log("DDVLCDEINIT playing=\(playing) mainBlockedMs=\(ms)")
                }
            }
        }
        if ProcessInfo.processInfo.environment["RETIK_AUDIOGUARD_TEST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let s = AVAudioSession.sharedInstance()
                try? s.setCategory(.playback, options: DYLaunchMute.sessionOptions); try? s.setActive(true)
                let before = DDAudioSessionGuard.blocked
                try? s.setActive(false, options: .notifyOthersOnDeactivation)
                let blockedVLC = DDAudioSessionGuard.blocked - before
                var ok = false
                DDAudioSessionGuard.allowDeactivate { ok = (try? s.setActive(false)) != nil }
                DYLiveModel.log("DDAUDIOGUARD selftest blockedForeign=\(blockedVLC) ownAllowed=\(ok) blockedTotal=\(DDAudioSessionGuard.blocked)")

                if let f = Bundle.main.url(forResource: "vlcprobe", withExtension: "mp4") ?? DYVideoCacheProbe.anyLocal() {
                    let v = VLCPlayerController()
                    try? s.setActive(true)
                    let b0 = DDAudioSessionGuard.blocked

                    let surface = UIView(frame: CGRect(x: 0, y: 0, width: 160, height: 90))
                    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(surface)
                    v.mediaPlayer.drawable = surface
                    v.play(url: f)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        v.stop()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            DYLiveModel.log("DDAUDIOGUARD vlc-test file=\(f.lastPathComponent) blockedByVLC=\(DDAudioSessionGuard.blocked - b0) played=\(v.duration)")
                            _ = v; surface.removeFromSuperview()
                        }
                    }
                } else { DYLiveModel.log("DDAUDIOGUARD vlc-test no local file") }
            }
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.environment["RETIK_RESET_HASHTAG_FILTER"] == "1" {
            UserDefaults.standard.removeObject(forKey: DYHashtagFilter.storageKey)
        }
        if let appearance = ProcessInfo.processInfo.environment["RETIK_APPEARANCE"] {
            if appearance == "reset" { UserDefaults.standard.removeObject(forKey: DDAppearance.key) }
            else { UserDefaults.standard.set(appearance, forKey: DDAppearance.key) }
        }

        if let m = ProcessInfo.processInfo.environment["RETIK_CHROME_MODE"] { UserDefaults.standard.set(m, forKey: "douyin_chrome_mode_v1") }
        if DYMessageFixture.enabled { UserDefaults.standard.set(0.36, forKey: "douyin_message_sidebar_fraction_v1") }
        #endif
        #if DEBUG

        if let aid = ProcessInfo.processInfo.environment["RETIK_ACTTEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 14) {
                Task { @MainActor in
                    let bridge = actTestBridge
                    do {
                        let ok = try await bridge.digg(aid, like: true)
                        LocalVideoLaunch.log("DDACTTEST digg ok=\(ok)")
                        let ok2 = try await bridge.digg(aid, like: false)
                        LocalVideoLaunch.log("DDACTTEST undigg ok=\(ok2)")
                    } catch { LocalVideoLaunch.log("DDACTTEST digg error \(error)") }
                    do {
                        let f = try await bridge.favorite(aid, add: true)
                        LocalVideoLaunch.log("DDACTTEST fav ok=\(f)")
                    } catch { LocalVideoLaunch.log("DDACTTEST fav error \(error)") }
                }
            }
        }

        if ProcessInfo.processInfo.environment["RETIK_LIVETEST"] == "1" {
            Task { @MainActor in
                let rooms = (try? await actTestBridge.fetchLive(reset: true)) ?? []
                LocalVideoLaunch.log("DDLIVE rooms=\(rooms.count)")
                for (i, r) in rooms.prefix(4).enumerated() {
                    guard let u = r.bestHLS else { continue }
                    for ref in ["https://live.douyin.com/", "https://live.douyin.com/\(r.webRid)", "https://www.douyin.com/"] {
                        var h = DYMedia.headers
                        h["Referer"] = ref
                        let asset = AVURLAsset(url: u, options: ["AVURLAssetHTTPHeaderFieldsKey": h])
                        let item = AVPlayerItem(asset: asset)
                        let p = AVPlayer(playerItem: item)
                        p.play()
                        try? await Task.sleep(nanoseconds: 7_000_000_000)
                        if i == 0, ref.hasSuffix(".com/") { LocalVideoLaunch.log("DDLIVEURL \(u.absoluteString)") }
                        LocalVideoLaunch.log("DDLIVE #\(i) ref=\(ref.suffix(12)) st=\(item.status.rawValue) size=\(item.presentationSize) n=\(item.tracks.count) types=\(item.tracks.compactMap { $0.assetTrack?.mediaType.rawValue }.joined(separator: ",")) t=\(String(format: "%.1f", p.currentTime().seconds))")
                        p.pause()
                    }
                }
                LocalVideoLaunch.log("DDLIVE done")
            }
        }

        if ProcessInfo.processInfo.environment["RETIK_BGTEST"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                LocalVideoLaunch.log("DDBG bgtest pauseAll")
                DDPlayback.shared.pauseAll()
            }
        }
        #endif
        return true
    }
}

@main
struct ReTikApp: App {
    @UIApplicationDelegateAdaptor(ReTikAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DDAppearance.key) private var appearance = DDAppearance.dark.rawValue

    @ObservedObject private var statusBar = DDStatusBarPolicy.shared

    init() {
        DispatchQueue.main.async { DYDebugSeed.applyIfPresent() }


        URLCache.shared = URLCache(memoryCapacity: 64 << 20,
                                   diskCapacity: 512 << 20,
                                   diskPath: "dd-url-cache")

        DYStorageFiles.cleanLeftoversAtLaunch()

        DYFeedModel.isSeen = { id in DYSeenHistory.enabled && DYSeenHistory.shared.contains(id) }
        DYLaunchMute.apply()

        Task { @MainActor in
            DYLogoutBlock.prepare()
            DYKeyStateProbe.log = { DYLiveModel.log($0) }
            DYPassportVerify.log = { DYLiveModel.log($0) }
            #if DEBUG
            DYPassportVerify.runDemoIfRequested()
            #endif
            DYSessionWatch.shared.start()
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if ProcessInfo.processInfo.environment["RETIK_SHARE_LAYOUT"] == "1" {
                    DYForwardLayoutProbe()
                } else if let rel = ProcessInfo.processInfo.environment["RETIK_RELATIONS_PROBE"],
                          rel == "following" || rel == "followers" {
                    DYRelationsProbe(kind: rel == "following" ? .following : .followers)
                } else if ProcessInfo.processInfo.environment["RETIK_NOTICE_PROBE"] == "1" {
                    DYNoticeProbe()
                } else if ProcessInfo.processInfo.environment["RETIK_MESSAGE_LAYOUT"] == "1" {
                    DYMessageLayoutProbe()
                } else if ProcessInfo.processInfo.environment["RETIK_APPEARANCE_WEB_FIXTURE"] == "1" || ProcessInfo.processInfo.environment["RETIK_APPEARANCE_WEB_LIVE"] == "1" {
                    DDAppearanceWebProbe()
                } else if ProcessInfo.processInfo.environment["RETIK_TITLETEST"] == "1" {
                    DYTitleLayoutProbe()
                } else if ProcessInfo.processInfo.environment["RETIK_LOGIN_AUTOCAP"] == "1" {

                    DYAppLoginScreen()
                } else if let target = LocalVideoLaunch.target {
                    LocalVideoPlaybackView(url: target.url, fillWidth: target.fill)
                } else {
                    DouyinFeedScreen()
                }
                #else
                DouyinFeedScreen()
                #endif
            }
            .onAppear { DDAppearance.applyToWindows(appearance) }
            .onChange(of: appearance) { _, value in DDAppearance.applyToWindows(value) }
            .statusBarHidden(statusBar.liveRoom)
            #if DEBUG
            .overlay(alignment: .topLeading) { DDAppearanceStateProbe() }
            #endif
            .modifier(DYHingeStateRoot())
            .modifier(DYCollectPromptHost(owner: .feed))
            .task(id: scenePhase) {
                if scenePhase == .active { await DYOfflineDownloads.shared.refreshRetention() }
            }
        }


        .onChange(of: scenePhase) { _, phase in
            #if DEBUG
            LocalVideoLaunch.log("DDSCENE phase=\(String(describing: phase))")
            #endif
            if phase == .active {



                for delay in [0.3, 1.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { DDStatusBarRefresh.run() }
                }
            }
            let signal: DYLiveSceneSignal
            switch phase {
            case .active: signal = .active
            case .background: signal = .background
            case .inactive: signal = .inactive
            @unknown default: signal = .inactive
            }
            switch DYLivePlaybackGate.sceneCommand(signal) {
            case .pause: DDPlayback.shared.pauseAll()
            case .resume: DDPlayback.shared.resumeAll()
            case .none: break
            }
        }
    }
}

struct DYOfflineAutomaticDownload: ViewModifier {
    let ready: Bool
    let candidateSource: (Int) async throws -> [DYAweme]

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(DYOfflineDownloads.automaticDownloadKey) private var enabled = false
    @AppStorage(DYOfflineDownloads.downloadTargetKey) private var target = DYOfflineDownloads.defaultDownloadTarget
    @ObservedObject private var downloads = DYOfflineDownloads.shared

    private var activeTarget: Int? {
        guard enabled, ready, scenePhase == .active, downloads.isOnWiFi,
              !downloads.isOffline, downloads.savedCount < target else { return nil }
        return target
    }

    func body(content: Content) -> some View {
        content.task(id: activeTarget) {
            guard activeTarget != nil else { return }
            await downloads.refreshRetention()
            guard !Task.isCancelled, activeTarget != nil else { return }
            downloads.startAutomatic(candidateSource: candidateSource)
        }
        .onChange(of: enabled) { _, enabled in
            if !enabled { downloads.stopAutomatic() }
        }
    }
}

#if DEBUG

@MainActor
let actTestBridge = DouyinBridge()



enum LocalVideoLaunch {
    static func log(_ s: String) {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("ddlog.txt")
        let line = "\(Date()) \(s)\n"
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: u) }
    }
    static var target: (url: URL, fill: Bool)? {
        let env = ProcessInfo.processInfo.environment
        guard let p = env["RETIK_LOCALVIDEO"] else { return nil }
        let url = p.hasPrefix("/") ? URL(fileURLWithPath: p)
            : FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(p)
        return (url, env["RETIK_LOCALFIT"] != "0")
    }
}

struct LocalVideoPlaybackView: View {
    let url: URL
    @State private var fillWidth: Bool

    init(url: URL, fillWidth: Bool) {
        self.url = url
        _fillWidth = State(initialValue: fillWidth)
    }

    var body: some View {
        ZStack {
            Color.ddBackground.ignoresSafeArea()
            PlayerPage.external(id: "local", title: url.lastPathComponent, url: url, durationSec: 20,
                                isActive: true, topInset: 0, bottomInset: 0, resumePosition: nil,
                                compactChrome: true, onEnded: nil, onDoubleTap: nil,
                                onSavePosition: { _ in }, onClose: {}, fillWidth: fillWidth,
                                onFillWidthChange: { fillWidth = $0 },
                                videoAspect: Double(ProcessInfo.processInfo.environment["RETIK_LOCALASPECT"] ?? "") ?? 0)
        }
    }
}
#endif

#if DEBUG

@MainActor enum DDApiProbe {
    static func run(_ b: DouyinBridge) async {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                let pre = #"""
                const sum = (name, r) => {
                  const d = parse(r.t) || {};
                  const lists = Object.keys(d).filter(k => Array.isArray(d[k])).map(k => k + ':' + d[k].length).join(',');
                  return name + ' http=' + r.s + ' code=' + d.status_code + ' msg=' + (d.status_msg || '') + ' lists=[' + lists + '] more=' + d.has_more + ' cur=' + (d.cursor ?? d.max_cursor) + ' keys=' + Object.keys(d).slice(0, 14).join('|') + (Object.keys(d).length ? '' : ' raw=' + (r.t || '').slice(0, 80));
                };
                """#

                let pick = await b.probe(pre + #"""
                const fr = await req('POST', '/aweme/v2/web/module/feed/?' + q({ module_id: '3003101', count: '10', refresh_index: '3', pull_type: '2', refer_type: '10' }), '');
                const list = (parse(fr.t) || {}).aweme_list || [];
                const a = list.find(a => a && a.statistics && a.statistics.comment_count > 50) || list[0] || {};
                return [a.aweme_id, (a.video && a.video.duration) || 60000, (a.author && a.author.sec_uid) || ''].join(' ');
                """#)
                LocalVideoLaunch.log("DDAPI pick=\(pick)")
                let parts = pick.split(separator: " ").map(String.init)
                _ = parts
                let base1 = "search_channel: 'aweme_video_web', keyword: '猫', search_source: 'normal_search', query_correct_type: '1', is_filter_search: '0', from_group_id: '', list_type: 'single'"
                let tests: [(String, String)] = [
                    ("p1", "const r = await req('GET', '/aweme/v1/web/search/item/?' + q({ \(base1), offset: '0', count: '16', need_filter_settings: '1' })); const d = parse(r.t) || {}; window.__sid = (d.log_pb||{}).impr_id || (d.extra||{}).logid || ''; return sum('p1', r) + ' impr=' + window.__sid + ' extra=' + JSON.stringify(d.extra||{}).slice(0,120);"),
                    ("p2-plain", "return sum('p2-plain', await req('GET', '/aweme/v1/web/search/item/?' + q({ \(base1), offset: '16', count: '16', need_filter_settings: '0' })));"),
                    ("p2-sid", "return sum('p2-sid', await req('GET', '/aweme/v1/web/search/item/?' + q({ \(base1), offset: '16', count: '16', need_filter_settings: '0', search_id: window.__sid || '' })));"),
                    ("p2-count10", "return sum('p2-count10', await req('GET', '/aweme/v1/web/search/item/?' + q({ \(base1), offset: '10', count: '10', need_filter_settings: '0', search_id: window.__sid || '' })));"),
                    ("p2-general", "return sum('p2-general', await req('GET', '/aweme/v1/web/general/search/single/?' + q({ search_channel: 'aweme_general', keyword: '猫', search_source: 'normal_search', query_correct_type: '1', is_filter_search: '0', from_group_id: '', offset: '10', count: '10', need_filter_settings: '0', list_type: 'single', search_id: window.__sid || '' })));"),
                ]
                for (name, body) in tests {
                    LocalVideoLaunch.log("DDAPI start \(name)")
                    let r = await withTaskGroup(of: String.self) { g -> String in
                        g.addTask { await b.probe(pre + body) }
                        g.addTask { try? await Task.sleep(nanoseconds: 30_000_000_000); return "TIMEOUT" }
                        let first = await g.next() ?? "?"
                        g.cancelAll()
                        return first
                    }
                    LocalVideoLaunch.log("DDAPI \(name): " + r.prefix(900))
                }
                LocalVideoLaunch.log("DDAPI done")

    }
}
#endif

#if DEBUG

@MainActor enum DDSearchCatProbe {
    static func run(_ b: DouyinBridge) async {
        try? await Task.sleep(nanoseconds: 8_000_000_000)
        let pre = #"""
        const shape = (name, r) => {
          const d = parse(r.t) || {};
          const arr = d.data || d.user_list || d.aweme_list || [];
          const first = Array.isArray(arr) && arr[0] ? arr[0] : {};
          const fk = Object.keys(first).slice(0, 12).join('|');
          const sub = first.aweme_info ? 'aweme_info' : first.user_info ? 'user_info' : first.lives ? 'lives' : first.aweme_mix_info ? 'mix' : first.card_info ? 'card' : '-';
          const types = Array.isArray(arr) ? [...new Set(arr.map(x => x && x.type))].join(',') : '-';
          const nil = d.search_nil_info ? (d.search_nil_info.search_nil_type || '') : '-';
          return name + ' http=' + r.s + ' code=' + d.status_code + ' n=' + (Array.isArray(arr) ? arr.length : -1) + ' more=' + d.has_more + ' cur=' + d.cursor + ' nil=' + nil + ' types=' + types + ' sub=' + sub + ' fk=' + fk + ' top=' + Object.keys(d).slice(0, 16).join('|');
        };
        const sb = { keyword: '无为', search_source: 'normal_search', query_correct_type: '1', is_filter_search: '0', from_group_id: '', offset: '0', count: '10', need_filter_settings: '1', list_type: 'single' };
        """#
        let tests: [(String, String)] = [
            ("l-raw", """
             const d = parse((await req('GET', '/aweme/v1/web/live/search/?' + q({ ...sb, search_channel: 'aweme_live' }))).t) || {};
             const l = ((d.data || [])[0] || {}).lives || {};
             const raw = typeof l.rawdata === 'string' ? (parse(l.rawdata) || {}) : (l.rawdata || {});
             const su = raw.stream_url || {};
             return 'l rawType=' + typeof l.rawdata + ' raw=' + Object.keys(raw).join('|') + ' || owner=' + Object.keys(raw.owner || {}).join('|').slice(0, 300) + ' || su=' + Object.keys(su).join('|') + ' hls=' + Object.keys(su.hls_pull_url_map || {}).join(',') + ' flv=' + Object.keys(su.flv_pull_url || {}).join(',') + ' || author=' + Object.keys(l.author || {}).filter(k => /nick|avatar|sec_uid|room/.test(k)).join(',');
            """),
            ("guide", """
             const d = parse((await req('GET', '/aweme/v1/web/search/item/?' + q({ ...sb, search_channel: 'aweme_video_web' }))).t) || {};
             return 'guide ' + (d.guide_search_words || []).slice(0, 5).map(w => JSON.stringify({ w: w.word, t: w.type, a: w.attached_text })).join(' ');
            """),
        ]
        for (name, body) in tests {
            let r = await withTaskGroup(of: String.self) { g -> String in
                g.addTask { await b.probe(pre + body) }
                g.addTask { try? await Task.sleep(nanoseconds: 30_000_000_000); return "TIMEOUT" }
                let first = await g.next() ?? "?"
                g.cancelAll()
                return first
            }
            DYLiveModel.log("DDSCAT \(r.prefix(700))")
        }
        DYLiveModel.log("DDSCAT done")
    }
}
#endif


@MainActor
final class DDStatusBarPolicy: ObservableObject {
    static let shared = DDStatusBarPolicy()
    @Published var liveRoom = false
}


enum DDStatusBarRefresh {
    @MainActor static func run() {
        var hidden = false
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                var vc = window.rootViewController
                while let current = vc {
                    current.setNeedsStatusBarAppearanceUpdate()
                    vc = current.presentedViewController
                }
            }
            hidden = hidden || (scene.statusBarManager?.isStatusBarHidden ?? false)
        }
        DYLiveModel.log("DDSTATUSBAR refresh hidden=\(hidden)")
    }
}
