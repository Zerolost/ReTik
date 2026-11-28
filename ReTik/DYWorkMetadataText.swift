import SwiftUI


struct DYWorkMetadataText: View {
    let item: DYAweme
    let active: Bool
    @State private var recovered: (id: String, city: String?, country: String?)?
    private struct Key: Hashable {
        let id: String; let active: Bool
        let city: String?; let country: String?
    }
    var body: some View {
        let stored = recovered?.id == item.id ? recovered : nil

        let cached = DYPublicationRegionClient.shared.cached(item.id)
        let place = DYPublicationRegion.name(for: item.publicationCityCode, country: item.publicationCountry)
            ?? DYPublicationRegion.name(for: stored?.city, country: stored?.country)
            ?? DYPublicationRegion.name(for: cached?.city, country: cached?.country)

        Group {
            if let text = DYPublicationRegion.metadata(item.metadataText(), place: place, resolved: stored != nil || cached != nil) {
                Text(text).accessibilityIdentifier("douyin.video.metadata")
            }
        }
        .task(id: Key(id: item.id, active: active,
                      city: item.publicationCityCode, country: item.publicationCountry)) {

            guard place == nil else { return }
            let result = await DYPublicationRegionClient.shared.lookup(item.id)
            guard !Task.isCancelled else { return }
            recovered = (item.id, result.city, result.country)
        }
    }
}
