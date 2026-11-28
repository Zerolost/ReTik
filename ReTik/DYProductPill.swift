import SwiftUI
import UIKit




struct DYProductPill: View {
    let product: DYAweme.Product
    var foreground: Color = .white
    @State private var webTarget: DYWebTarget?
    @AppStorage(DYFeedExtras.productKey) private var enabled = true
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if enabled { pill }
    }

    private var pill: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "cart.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(theme.status.warning.color(for: scheme))
                if let s = product.image, let u = URL(string: s) {
                    CachedAsyncImage(url: u) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                Text(product.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(foreground)
                    .lineLimit(1)
                if let sales = product.sales, sales > 0 {
                    Text("已售\(DYProductPill.salesText(sales))")
                        .font(.caption2)
                        .foregroundStyle(foreground.opacity(0.7))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule().fill(.black.opacity(0.38)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 280, alignment: .leading)
        .accessibilityLabel("商品：\(product.title)")
        .accessibilityIdentifier("douyin.video.product")
        .fullScreenCover(item: $webTarget) { t in DouyinWebScreen(start: t.url) }
    }

    static func salesText(_ n: Int) -> String {
        n >= 10_000 ? String(format: "%.1f万", Double(n) / 10_000) : String(n)
    }


    var appURL: URL? {
        let pid = product.promotionId ?? product.id
        var c = URLComponents()
        c.scheme = "snssdk1128"; c.host = "ec_goods_detail"
        c.queryItems = [.init(name: "promotion_id", value: pid), .init(name: "source_page", value: "video"),
                        .init(name: "enter_from", value: "video")]
        return c.url
    }



    var webFallbackURL: URL? {
        URL(string: "https://haohuo.jinritemai.com/views/product/detail?id=\(product.id)")
    }

    private func open() {
        DYLiveModel.log("DDPRODUCT tap id=\(product.id)")
        guard let app = appURL else { openWeb(); return }

        UIApplication.shared.open(app, options: [:]) { opened in
            DYLiveModel.log("DDPRODUCT app=\(opened)")
            if !opened { openWeb() }
        }
    }

    private func openWeb() {
        if let u = webFallbackURL { webTarget = DYWebTarget(url: u) }
    }
}
