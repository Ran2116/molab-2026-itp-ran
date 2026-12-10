import SwiftUI
import SwiftData
import MapKit

/// All letters collected at (roughly) the same spot.
struct LetterSpot: Identifiable {
    let id: String               // spot key, see MapTabView.spotKey
    let coordinate: CLLocationCoordinate2D
    let place: String?
    let newest: Glyph
    let count: Int
}

/// Map tab: where your letters came from. Tap a pin → the letters found there →
/// a letter's detail page (pushed here, so Back returns to the map).
struct MapTabView: View {
    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]
    @State private var path: [Route] = []
    @State private var position: MapCameraPosition = .automatic
    @State private var selectedSpot: LetterSpot?
    @State private var pendingGlyph: PersistentIdentifier?   // picked in the spot sheet, opened after it closes

    /// Letters within ~10 m of each other share a key (and a pin).
    static func spotKey(_ g: Glyph) -> String? {
        guard let lat = g.latitude, let lon = g.longitude else { return nil }
        return String(format: "%.4f,%.4f", lat, lon)
    }

    private var spots: [LetterSpot] {
        let groups = Dictionary(grouping: glyphs.filter { Self.spotKey($0) != nil }) { Self.spotKey($0)! }
        return groups.map { key, items in
            LetterSpot(id: key,
                       coordinate: CLLocationCoordinate2D(latitude: items[0].latitude!,
                                                          longitude: items[0].longitude!),
                       place: items.first(where: { $0.placeName != nil })?.placeName,
                       newest: items[0],
                       count: items.count)
        }
    }

    var body: some View {
        let spots = self.spots
        NavigationStack(path: $path) {
            ZStack(alignment: .top) {
                // always a real map (centred on you when there are no pins yet)
                Map(position: $position) {
                    ForEach(spots) { spot in
                        Annotation("", coordinate: spot.coordinate) {
                            Button { selectedSpot = spot } label: { SpotPin(spot: spot) }
                                .buttonStyle(.plain)
                        }
                        .annotationTitles(.hidden)
                    }
                    UserAnnotation()
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .mapControls { MapUserLocationButton() }
                .ignoresSafeArea()
                .overlay(alignment: .bottom) {
                    if spots.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No places yet")
                                .font(.serif(22))
                                .foregroundStyle(Mist.ink)
                            Text("Letters you collect with location on will appear here as pins.")
                                .font(.system(size: 14))
                                .foregroundStyle(Mist.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                }

                // glass title card over the map
                PageHeader(title: "Map", detail: "\(spots.count) place\(spots.count == 1 ? "" : "s")", size: 34)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .glass(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
            }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) { MistTabBar(fade: false) }
            .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
            .sheet(item: $selectedSpot, onDismiss: {
                if let id = pendingGlyph {
                    pendingGlyph = nil
                    path.append(.glyph(id))
                }
            }) { spot in
                SpotSheet(spotID: spot.id, place: spot.place) { id in
                    pendingGlyph = id
                    selectedSpot = nil
                }
                .presentationDetents([.fraction(0.45), .large])
                .presentationBackground(.ultraThinMaterial)
                .presentationCornerRadius(28)
            }
        }
    }
}

/// The pin: newest letter as a small tile, with a count.
struct SpotPin: View {
    let spot: LetterSpot

    var body: some View {
        Color.clear
            .frame(width: 40, height: 48)
            .overlay { GlyphArt(glyph: spot.newest, fill: true) }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
            .overlay(alignment: .topTrailing) {
                if spot.count > 1 {
                    Text("\(spot.count)")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Mist.ink, in: Capsule())
                        .offset(x: 8, y: -8)
                }
            }
    }
}

/// Every letter collected at one spot. Reads live from SwiftData.
struct SpotSheet: View {
    let spotID: String
    let place: String?
    var onPick: (PersistentIdentifier) -> Void

    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]

    private var items: [Glyph] { glyphs.filter { MapTabView.spotKey($0) == spotID } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(place ?? "Letters here")
                        .font(.serif(26))
                        .foregroundStyle(Mist.ink)
                        .lineLimit(2)
                    Text("\(items.count) letter\(items.count == 1 ? "" : "s")")
                        .font(.system(size: 14))
                        .foregroundStyle(Mist.muted)
                }
                if items.isEmpty {
                    Text("No letters here anymore.")
                        .foregroundStyle(Mist.muted)
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
                        ForEach(items) { glyph in
                            Button { onPick(glyph.persistentModelID) } label: {
                                GlyphCard(glyph: glyph, caption: glyph.character)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(20)
        }
    }
}

#Preview {
    MapTabView()
        .environment(AppRouter())
        .modelContainer(for: [Glyph.self, SourcePhoto.self], inMemory: true)
}
