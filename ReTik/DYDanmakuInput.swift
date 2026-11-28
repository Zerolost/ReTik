import SwiftUI





@MainActor
final class DYDanmakuModel: ObservableObject {
    @Published var items: [DYDanmaku] = []
    @Published var showInput = false
    @Published var draft = ""
    @Published var sending = false
    private var loaded = false


    func load(_ item: DYAweme, isCurrent: Bool, bridge: DouyinBridge?) async {
        guard isCurrent, !loaded, item.images.isEmpty, let b = bridge else { return }
        loaded = true

        for await chunk in b.danmakuStream(item.id, durationMs: Int(item.duration * 1000)) {
            items = DYDanmaku.merged(items, chunk)
        }

        if Task.isCancelled { loaded = false }
        let sorted = items.map(\.offset).sorted()
        let gapMax = zip(sorted, sorted.dropFirst()).map { $1 - $0 }.max() ?? 0
        DYLiveModel.log("DDDM id=\(item.id) n=\(items.count) dur=\(String(format: "%.1f", item.duration))s range=\(sorted.first.map { String(format: "%.1f", $0) } ?? "-")..\(sorted.last.map { String(format: "%.1f", $0) } ?? "-") gapMax=\(String(format: "%.1f", gapMax))s afterHalf=\(sorted.filter { $0 > item.duration / 2 }.count)")
    }


    func send(_ item: DYAweme, bridge: DouyinBridge?, onToast: ((String) -> Void)?) async -> Bool {
        let text = draft.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !sending, let b = bridge else { return false }
        sending = true
        defer { sending = false }
        let at = DDNowPlaying.id == item.id ? DDNowPlaying.time : 0
        do {
            let id = try await b.postDanmaku(item.id, text: text, offset: at)

            items.append(DYDanmaku(id: id, text: text, offset: at + 0.3))
            items.sort { $0.offset < $1.offset }
            draft = ""
            showInput = false
            onToast?("弹幕已发送")
            return true
        } catch {
            onToast?("弹幕发送失败：\(error.localizedDescription)")
            return false
        }
    }
}


struct DYDanmakuBar: View {
    @ObservedObject var model: DYDanmakuModel
    var focused: FocusState<Bool>.Binding
    let onSend: () -> Void
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            TextField("", text: $model.draft, prompt: Text("发个弹幕见证当下").foregroundStyle(.white.opacity(0.5)))
                .foregroundStyle(.white)
                .focused(focused)
                .submitLabel(.send)
                .onSubmit(onSend)
                .padding(.horizontal, 14).frame(height: 40)
                .background(Capsule().fill(.black.opacity(0.6)))
                .accessibilityIdentifier("douyin.danmaku.input")
            Button(action: onSend) {
                if model.sending { ProgressView().tint(.white) }
                else { Text("发送").font(.subheadline.weight(.semibold)) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 40)
            .background(Capsule().fill(theme.accent.color(for: scheme)))
            .disabled(model.draft.trimmingCharacters(in: .whitespaces).isEmpty || model.sending)
            .accessibilityIdentifier("douyin.danmaku.send")
            Button { model.showInput = false; focused.wrappedValue = false } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: 36, height: 40)
            }
            .accessibilityIdentifier("douyin.danmaku.close")
        }
        .padding(.horizontal, 12)
    }
}
