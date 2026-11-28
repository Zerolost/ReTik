import SwiftUI






enum DYPagerWindow {
    static let behind = 1

    static var ahead: Int { min(max(DYVideoCache.limit, 1), 10) }

    static let coverRange = 4

    static func mounts(_ index: Int, current: Int) -> Bool {
        index >= current - behind && index <= current + ahead
    }
    static func showsCover(_ index: Int, current: Int) -> Bool {
        abs(index - current) <= coverRange
    }
    static func currentIndex(_ items: [DYAweme], _ id: String?) -> Int {
        guard let id else { return 0 }
        return items.firstIndex { $0.id == id } ?? 0
    }
}


struct DYPagerPlaceholder: View {
    let item: DYAweme
    let showsCover: Bool
    var body: some View {
        ZStack {
            Color.black
            if showsCover, let s = item.cover ?? item.images.first, let u = URL(string: s) {
                CachedAsyncImage(url: u) { img in img.resizable().scaledToFit() } placeholder: { Color.black }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}



struct DYPagerStack<Page: View>: View {
    let items: [DYAweme]
    let currentID: String?
    @ViewBuilder let page: (DYAweme) -> Page
    var pageAxes: Axis.Set = [.horizontal, .vertical]
    @State private var centerID: String?
    @State private var shiftToken = 0

    static var shiftDelay: TimeInterval { 0.45 }

    var body: some View {

        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                page(item)
                    .containerRelativeFrame(pageAxes)
                    .id(item.id)
            }
        }
    }
}
