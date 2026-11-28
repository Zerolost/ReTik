#if DEBUG
import SwiftUI




struct DYRelationsProbe: View {
    @State private var target: DYRelationsTarget?
    @State private var text = "取账号信息…"
    private let bridge = DouyinBridge()
    private let kind: DYRelationKind

    init(kind: DYRelationKind) { self.kind = kind }

    var body: some View {
        Group {
            if let target {
                DYRelationsScreen(bridge: bridge, kind: target.kind, uid: target.user.uid, secUid: target.user.secUid)
            } else {
                Text(text).font(.footnote).padding()
            }
        }
        .task {
            do {
                let u = try await bridge.selfProfile()
                target = DYRelationsTarget(kind: kind, user: u)
            } catch {
                text = "取账号失败：\(error.localizedDescription)"
            }
        }
    }
}
#endif
