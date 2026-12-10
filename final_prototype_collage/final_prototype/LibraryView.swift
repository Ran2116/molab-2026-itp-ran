import SwiftUI
import SwiftData
import MapKit

// MARK: - Shelf (tab)

enum ShelfMode: String, CaseIterable {
    case letters = "Letters"
    case colors = "Colors"
    case photos = "Photos"
    case map = "Map"
}

/// The Shelf: A–Z tiles (or the original photos). Tap a letter → its page → one letter's detail.
struct ShelfView: View {
    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]
    @Query(sort: \SourcePhoto.createdAt, order: .reverse) private var photos: [SourcePhoto]
    @Environment(AppRouter.self) private var router
    @State private var path: [Route] = []
    @State private var mode: ShelfMode = .letters
    @State private var tagFilter: String?       // a style tag ("serif", "neon"…), nil = all
    @State private var selectedColor: String?   // the colour shown on the Colors view
    @State private var backdrop: UIImage?

    static let alphabet = (65...90).map { String(UnicodeScalar($0)!) }   // "A"..."Z"

    /// Tags that at least one letter has: type families first (serif, script…), then how it's made.
    private var availableTags: [String] {
        let present = Set(glyphs.flatMap(\.tags))
        return (LetterTags.styles + LetterTags.makes).filter { present.contains($0) }
    }

    /// The chosen tag, if it still exists.
    private var activeTag: String? { tagFilter.flatMap { availableTags.contains($0) ? $0 : nil } }

    /// Colour families that at least one letter has, in display order.
    private var availableColors: [String] {
        let present = Set(glyphs.compactMap(\.colorName))
        return LetterColors.names.map(\.name).filter { present.contains($0) }
    }

    /// The colour picked on the Colors view (the first one until you pick).
    private var currentColor: String? {
        if let selectedColor, availableColors.contains(selectedColor) { return selectedColor }
        return availableColors.first
    }

    private var shown: [Glyph] {
        guard let activeTag else { return glyphs }
        return glyphs.filter { $0.tags.contains(activeTag) }
    }

    private var byShelf: [String: [Glyph]] { Dictionary(grouping: shown, by: \.shelf) }

    /// A–Z always; "0–9" and "#" only if something is in them.
    private var shelves: [String] {
        Self.alphabet + ["0–9", "#"].filter { byShelf[$0]?.isEmpty == false }
    }

    private var foundCount: Int { Self.alphabet.filter { byShelf[$0]?.isEmpty == false }.count }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if mode == .map { mapPage } else { listPage }
            }
            .background { MistBackground(photo: backdrop) }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) { MistTabBar(fade: mode != .map) }
            .navigationDestination(for: Route.self) { RouteDestination(route: $0) }
        }
        // the newest photo tints the fog
        .task(id: photos.first?.persistentModelID) {
            guard let data = photos.first?.imageData else { backdrop = nil; return }
            backdrop = await Task.detached(priority: .utility) { PhotoTools.thumbnail(data, maxPixel: 300) }.value
        }
        .task(id: glyphs.count) {
            await fillMissingColors()
            await fillMissingStyles()
        }
        // sent back here (after collecting or making vectors): Letters · All, from the top
        .onChange(of: router.shelfReset) { _, _ in
            path = []
            mode = .letters
            tagFilter = nil
        }
    }

    /// Map view: the same title and switcher as the other views, then the map in a framed box.
    private var mapPage: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(title: "Shelf", detail: headerDetail)
            MistSegmented(selection: $mode, options: ShelfMode.allCases) { $0.rawValue }
            ShelfMapView(path: $path)
                .cutCard(border: 6)
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    /// Letters, Colors and Photos: one scrolling page.
    private var listPage: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PageHeader(title: "Shelf",
                               detail: headerDetail)
                    MistSegmented(selection: $mode, options: ShelfMode.allCases) { $0.rawValue }

                    if mode == .letters && !availableTags.isEmpty {
                        tagRow
                    }

                    if glyphs.isEmpty {
                        emptyState
                    } else {
                        switch mode {
                        case .letters: lettersGrid
                        case .colors: colorsView
                        case .photos: photosGrid
                        case .map: EmptyView()
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
    }

    private var lettersGrid: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                ForEach(shelves, id: \.self) { key in
                    let items = byShelf[key] ?? []
                    NavigationLink(value: Route.letter(key, tag: activeTag)) {
                        LetterTile(letter: key, glyph: items.first, count: items.count,
                                   highlighted: items.contains { router.justCollected.contains($0.persistentModelID) })
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// One row of style tags: All · Serif · Script · Hand-painted… (only tags your letters have).
    private var tagRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                chip("All", on: activeTag == nil) { tagFilter = nil }
                ForEach(availableTags, id: \.self) { tag in
                    chip(LetterTags.label(tag), on: activeTag == tag) { tagFilter = tag }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        UnderlineTab(title: title, on: on, action: action)
    }

    private var headerDetail: String {
        switch mode {
        case .letters: return "\(foundCount) of 26 letters"
        case .colors: return "\(availableColors.count) colour\(availableColors.count == 1 ? "" : "s")"
        case .photos: return "\(photos.count) photo\(photos.count == 1 ? "" : "s")"
        case .map:
            let n = Set(glyphs.compactMap(ShelfMapView.spotKey)).count
            return "\(n) place\(n == 1 ? "" : "s")"
        }
    }

    /// Letters the AI hasn't looked at yet (collected offline, or before styles existed) get tagged
    /// here when it's reachable: one question per word, a few words at a time.
    private func fillMissingStyles() async {
        guard AIWordReader.isEnabled, await AIWordReader.isReachable() else { return }
        let todo = glyphs.filter { $0.styleChecked != true && $0.styleTag == nil }
        let groups = Dictionary(grouping: todo) { g in
            "\(g.photo.map { "\($0.persistentModelID.hashValue)" } ?? "none")|\(g.sourceWord ?? g.character)"
        }
        for items in groups.values.prefix(12) {
            guard let first = items.first, let letter = UIImage(data: first.imageData)?.cgImage else { continue }
            let photoImage = first.photo.flatMap { PhotoTools.thumbnail($0.imageData, maxPixel: 768)?.cgImage }
            let style = await AIWordReader.describe(word: letter, photo: photoImage)
            for g in items where g.modelContext != nil && !g.isDeleted {
                g.styleChecked = true
                guard let style else { continue }
                g.styleTag = style.style
                g.makeTag = style.make
                g.shopType = style.shop
                if g.vector == nil, let c = style.color { g.colorName = c }
            }
        }
    }

    /// Letters grouped by colour: pick a colour by name, see every letter in it.
    private var colorsView: some View {
        let current = currentColor
        let items = glyphs.filter { $0.colorName == current }
            .sorted { $0.character.lowercased() < $1.character.lowercased() }
        return VStack(alignment: .leading, spacing: 16) {
            if !availableColors.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 18) {
                        ForEach(availableColors, id: \.self) { name in
                            colorChip(name, on: name == current)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollClipDisabled()

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 14) {
                    ForEach(items) { g in
                        NavigationLink(value: Route.glyph(g.persistentModelID)) {
                            // colours come from the vector, so show the vector (the crop if there isn't one)
                            GlyphCard(glyph: g, showVector: true, caption: g.character)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// "● Red", "● Yellow"… a colour name with a small swatch.
    private func colorChip(_ name: String, on: Bool) -> some View {
        UnderlineTab(title: name.capitalized, on: on, action: { selectedColor = name }) {
            Circle()
                .fill(Color(hex: LetterColors.swatch(name)))
                .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
                .frame(width: 10, height: 10)
        }
    }

    /// Letters saved before colours existed get theirs here, a few at a time, in the background.
    private func fillMissingColors() async {
        for g in glyphs.filter({ $0.colorName == nil }).prefix(80) {
            let data = g.imageData
            let result = await Task.detached(priority: .utility) { () -> (hex: String, name: String)? in
                guard let cg = UIImage(data: data)?.cgImage, let c = WordSplitter.inkColor(cg) else { return nil }
                return (LetterColors.hex(r: c.r, g: c.g, b: c.b), LetterColors.name(r: c.r, g: c.g, b: c.b))
            }.value
            guard g.modelContext != nil, !g.isDeleted else { continue }
            g.inkColorHex = result?.hex
            g.colorName = result?.name ?? ""   // "" = tried, no clear colour
        }
    }

    private var photosGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(photos) { photo in
                NavigationLink(value: Route.photo(photo.persistentModelID)) {
                    PhotoCard(photo: photo)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                ForEach(Array(Self.alphabet.prefix(10)), id: \.self) { LetterTile(letter: $0, glyph: nil) }
            }
            Text("Nothing on the shelf yet")
                .font(.serif(26))
                .foregroundStyle(Mist.ink)
                .padding(.top, 8)
            Button("Collect your first letters") { router.tab = .collect }
                .buttonStyle(.mist)
                .padding(.top, 8)
        }
    }
}

/// Photo tile on the Shelf's Photos view.
struct PhotoCard: View {
    let photo: SourcePhoto

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .aspectRatio(0.9, contentMode: .fit)
                .overlay { StoredPhotoImage(data: photo.imageData, maxPixel: 600) }
                .clipped()
            VStack(alignment: .leading, spacing: 1) {
                Text("\(photo.glyphs.count) letter\(photo.glyphs.count == 1 ? "" : "s")")
                    .font(.serif(18))
                    .foregroundStyle(Mist.ink)
                Text(photo.placeName ?? photo.createdAt.formatted(.dateTime.month().day()))
                    .font(.ui(12))
                    .foregroundStyle(Mist.muted)
                    .lineLimit(1)
            }
            .padding(.top, 8)
            .padding(.bottom, 4)
        }
        .padding([.top, .horizontal], 8)
        .padding(.bottom, 6)
        .background(Mist.card)
        .shadow(color: Mist.shadow.opacity(0.2), radius: 4, y: 3)
        .rotationEffect(.degrees(cardTilt(photo.placeName ?? "\(photo.createdAt.timeIntervalSince1970)", max: 2)))
        .contentShape(Rectangle())
    }
}

// MARK: - Pages shared by Shelf and Map

/// Builds the page for a Route. Used by both tabs' navigation stacks.
struct RouteDestination: View {
    let route: Route
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        switch route {
        case .letter(let key, let tag):
            LetterPageView(shelf: key, tag: tag)
        case .glyph(let id):
            if let glyph = modelContext.model(for: id) as? Glyph {
                GlyphDetailView(glyph: glyph)
            } else { gone }
        case .photo(let id):
            if let photo = modelContext.model(for: id) as? SourcePhoto {
                PhotoDetailView(photo: photo)
            } else { gone }
        case .vector(let id):
            if let glyph = modelContext.model(for: id) as? Glyph {
                VectorEditorView(glyph: glyph).id(id)
            } else { gone }
        case .vectorQueue(let ids):
            VectorQueueView(ids: ids)
        }
    }

    private var gone: some View {
        ContentUnavailableView("Not found", systemImage: "questionmark")
    }
}

/// Clear navigation bar so the fog shows through; the system back button keeps swipe-back working.
private struct MistNavBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
    }
}

extension View {
    func mistNavBar() -> some View { modifier(MistNavBar()) }
}

// MARK: - One letter's page (all versions of "A")

struct LetterPageView: View {
    let shelf: String
    var tag: String? = nil      // only letters with this style tag

    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]
    @Environment(\.modelContext) private var modelContext
    @Environment(AppRouter.self) private var router

    private var items: [Glyph] {
        glyphs.filter {
            $0.shelf == shelf && (tag == nil || $0.tags.contains(tag!))
        }
    }

    private var filterNote: String {
        tag.map { " · \(LetterTags.label($0))" } ?? ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeader(title: shelf,
                           detail: (items.isEmpty ? "Not found yet" : "\(items.count) found") + filterNote,
                           size: 64)

                if items.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        LetterTile(letter: shelf, glyph: nil)
                            .frame(width: 110)
                        Button("Collect letters") { router.tab = .collect }
                            .buttonStyle(.mist)
                            .padding(.top, 8)
                    }
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
                        ForEach(items) { glyph in
                            NavigationLink(value: Route.glyph(glyph.persistentModelID)) {
                                GlyphCard(glyph: glyph, showVector: false, caption: glyph.sourceWord)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    modelContext.delete(glyph)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background { MistBackground() }
        .mistNavBar()
    }
}

// MARK: - One letter: sign photo, crop, vector

struct GlyphDetailView: View {
    let glyph: Glyph   // SwiftData object; edits show up everywhere

    enum Look: String, CaseIterable {   // order shown in the switcher
        case letter = "Photo"
        case vector = "Vector"
        case cutout = "Cutout"   // EXPERIMENT (cutout)
    }

    @State private var look: Look = .letter
    @State private var renaming = false
    @State private var newCharacter = ""
    @State private var confirmDelete = false
    @State private var vectorPNG: Data?        // ready-made PNG of the vector, for Export
    @State private var showMap = false
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    // EXPERIMENT (cutout): "Cutout" only shows once the letter has a vector
    private var looks: [Look] {
        Cutout.isEnabled && glyph.vector != nil ? Look.allCases : [.letter, .vector]
    }
    private var fileName: String { "letter-\(glyph.character)" }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                // the letter itself as the title; tap to fix it if it was read wrong
                Button {
                    newCharacter = glyph.character
                    renaming = true
                } label: {
                    PageHeader(title: glyph.character)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change letter")

                VStack(spacing: 16) {
                    hero
                        .frame(height: 300)
                    MistSegmented(selection: $look, options: looks) { $0.rawValue }
                }
                .animation(.snappy(duration: 0.25), value: look)

                // one tidy list: word, place, date, style
                VStack(spacing: 0) {
                    if let word = glyph.sourceWord {
                        InfoRow(label: "word") {
                            if let photo = glyph.photo, photo.lettersInOrder.count > 1 {
                                siblingStrip(photo)
                            } else {
                                Text(word)
                            }
                        } trailing: {
                            if let photo = glyph.photo {
                                NavigationLink(value: Route.photo(photo.persistentModelID)) {
                                    Doodle("chevron.right", size: 17)
                                        .foregroundStyle(Mist.muted)
                                        .frame(width: 32, height: 40)
                                }
                                .accessibilityLabel("See photo")
                            }
                        }
                    }
                    if let lat = glyph.latitude, let lon = glyph.longitude {
                        Button {
                            withAnimation(.snappy) { showMap.toggle() }
                        } label: {
                            InfoRow(label: "place") {
                                Text(glyph.placeName.map { $0.components(separatedBy: ",").first ?? $0 } ?? "on the map")
                                    .lineLimit(1)
                            } trailing: {
                                Doodle(showMap ? "chevron.up" : "mappin", size: 17)
                                    .foregroundStyle(Mist.muted)
                                    .frame(width: 32, height: 40)
                            }
                        }
                        .buttonStyle(.plain)
                        if showMap {
                            miniMap(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                                .padding(.vertical, 10)
                        }
                    }
                    InfoRow(label: "date") {
                        Text(glyph.createdAt.formatted(.dateTime.month().day().year()))
                    }
                    if let line = glyph.styleLine {
                        InfoRow(label: "style") { Text(line).lineLimit(2) }
                    }
                }
                .padding(.horizontal, 6)

                NoteField(placeholder: "add a note about this letter…",
                          text: Binding(get: { glyph.note ?? "" },
                                        set: { glyph.note = $0.isEmpty ? nil : $0 }))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background { MistBackground() }
        .mistNavBar()
        .safeAreaInset(edge: .bottom) {
            NavigationLink(value: Route.vector(glyph.persistentModelID)) {
                DoodleLabel(glyph.vector == nil ? "Make vector" : "Edit vector", icon: "scribble.variable")
            }
            .buttonStyle(.mist)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { moreMenu }
        }
        .alert("Which letter is this?", isPresented: $renaming) {
            TextField("Letter", text: $newCharacter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save") {
                if let c = newCharacter.trimmingCharacters(in: .whitespaces).first {
                    glyph.character = String(c)   // it moves to the right shelf by itself
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this letter?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
        }
        .task(id: glyph.vectorData) { vectorPNG = renderVectorPNG() }
    }

    /// Transparent PNG of the vector, 1024 px tall.
    private func renderVectorPNG() -> Data? {
        guard let v = glyph.vector, v.shape.height > 0 else { return nil }
        let h: CGFloat = 1024
        let w = h * CGFloat(v.shape.width / v.shape.height)
        let view = VectorLetterShape(shape: v.shape)
            .fill(Color(hex: v.colorHex), style: FillStyle(eoFill: true))
            .frame(width: w, height: h)
        let renderer = ImageRenderer(content: view)
        renderer.isOpaque = false
        renderer.scale = 1
        return renderer.uiImage?.pngData()
    }

    @ViewBuilder
    private var hero: some View {
        switch look {
        case .letter:
            // the crop, as large as fits, as a cut-out card hugging the photo
            GlyphArt(glyph: glyph)
                .frame(maxWidth: 260, maxHeight: 290)
                .cutCard(border: 6)
        case .vector:
            if glyph.vector != nil {
                GlyphArt(glyph: glyph, preferVector: true)
                    .padding(24)
                    .frame(width: 250, height: 290)
            } else {
                VStack(spacing: 8) {
                    Doodle("scribble.variable", size: 36)
                    Text("No vector yet")
                        .font(.serif(20))
                }
                .foregroundStyle(Mist.muted)
                .frame(width: 250, height: 290)
                .background(Mist.canvas)
                .cutCard(border: 6)
            }
        case .cutout:   // EXPERIMENT (cutout)
            if let cut = Cutout.image(for: glyph) {
                Image(uiImage: cut)
                    .resizable()
                    .scaledToFit()
                    .padding(24)
                    .frame(width: 250, height: 290)
            } else {
                GlyphArt(glyph: glyph)
                    .frame(maxWidth: 260, maxHeight: 290)
                    .cutCard(border: 6)
            }
        }
    }

    /// The word's letters, small, this one solid and the others faded. Each opens its own page.
    private func siblingStrip(_ photo: SourcePhoto) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(photo.lettersInOrder) { g in
                    let isMe = g.persistentModelID == glyph.persistentModelID
                    NavigationLink(value: Route.glyph(g.persistentModelID)) {
                        Color.clear
                            .frame(width: 22, height: 28)
                            .overlay { GlyphArt(glyph: g, fill: true) }
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .opacity(isMe ? 1 : 0.35)
                    }
                    .buttonStyle(.plain)
                    .disabled(isMe)
                }
            }
            .padding(.vertical, 6)
        }
    }

    /// Where it was found. Just a picture of the spot; the Map tab has the full map.
    private func miniMap(_ c: CLLocationCoordinate2D) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Map(initialPosition: .region(MKCoordinateRegion(center: c, latitudinalMeters: 350, longitudinalMeters: 350)),
                interactionModes: []) {
                Marker(glyph.character, coordinate: c)
                    .tint(Mist.ink)
            }
            .frame(height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .cutCard(border: 5)
            .allowsHitTesting(false)
        }
    }

    private var moreMenu: some View {
        Menu {
            ShareLink(item: PNGExport(data: glyph.imageData, name: "\(fileName)-crop"),
                      preview: SharePreview("\(fileName)-crop.png")) {
                Label("Export crop (PNG)", systemImage: "photo")
            }
            if let v = glyph.vector {
                ShareLink(item: SVGExport(svg: Vectorizer.svg(for: v.shape, colorHex: v.colorHex), name: fileName),
                          preview: SharePreview("\(fileName).svg")) {
                    Label("Export vector (SVG)", systemImage: "doc")
                }
                if let vectorPNG {
                    ShareLink(item: PNGExport(data: vectorPNG, name: fileName),
                              preview: SharePreview("\(fileName).png")) {
                        Label("Export vector (PNG)", systemImage: "photo.artframe")
                    }
                }
                // EXPERIMENT (cutout)
                if let cutPNG = Cutout.pngData(for: glyph) {
                    ShareLink(item: PNGExport(data: cutPNG, name: "\(fileName)-cutout"),
                              preview: SharePreview("\(fileName)-cutout.png")) {
                        Label("Export cutout (PNG)", systemImage: "scissors")
                    }
                }
                Button("Remove vector", systemImage: "scribble") {
                    glyph.vector = nil
                    // back to the colour guessed from the photo
                    glyph.colorName = glyph.inkColorHex.flatMap { LetterColors.name(hex: $0) }
                    look = .letter
                }
            }
            Divider()
            Button("Delete letter", systemImage: "trash", role: .destructive) { confirmDelete = true }
        } label: {
            Doodle("ellipsis", size: 20)
                .foregroundStyle(Mist.ink)
                .frame(width: 36, height: 36)
                .glass(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    /// Leave the page first, then delete, so the page never shows a deleted letter.
    private func delete() {
        let g = glyph
        let context = modelContext
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            context.delete(g)
            try? context.save()
        }
    }
}

// MARK: - One original photo

struct PhotoDetailView: View {
    let photo: SourcePhoto

    @State private var confirmDelete = false
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    private var letters: [Glyph] { photo.lettersInOrder }
    private var notVector: [Glyph] { letters.filter { $0.vector == nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SignPhotoView(data: photo.imageData, boxes: letters.compactMap(\.box))
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(photo.placeName ?? "Photo")
                        .font(.serif(30))
                        .foregroundStyle(Mist.ink)
                    Text("\(letters.count) letter\(letters.count == 1 ? "" : "s") · \(photo.createdAt.formatted(.dateTime.month().day().year()))")
                        .font(.ui(15))
                        .foregroundStyle(Mist.muted)
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 12) {
                    ForEach(letters) { g in
                        NavigationLink(value: Route.glyph(g.persistentModelID)) {
                            GlyphCard(glyph: g, caption: g.character)
                        }
                        .buttonStyle(.plain)
                    }
                }

                NoteField(placeholder: "Add a note about this photo…",
                          text: Binding(get: { photo.note ?? "" },
                                        set: { photo.note = $0.isEmpty ? nil : $0 }))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background { MistBackground() }
        .mistNavBar()
        .safeAreaInset(edge: .bottom) {
            if !notVector.isEmpty {
                NavigationLink(value: Route.vectorQueue(notVector.map(\.persistentModelID))) {
                    DoodleLabel("Make vectors · \(notVector.count)", icon: "scribble.variable")
                }
                .buttonStyle(.mist)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Delete photo and its letters", systemImage: "trash", role: .destructive) {
                        confirmDelete = true
                    }
                } label: {
                    Doodle("ellipsis", size: 20)
                        .foregroundStyle(Mist.ink)
                        .frame(width: 36, height: 36)
                        .glass(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .confirmationDialog("Delete this photo and its \(letters.count) letters?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                let p = photo
                let context = modelContext
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    context.delete(p)
                    try? context.save()
                }
            }
        }
    }
}

// MARK: - Notes

/// A soft text box for the user's own notes. Saves as you type.
struct NoteField: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Notes")
                .font(.ui(17, .semibold))
                .foregroundStyle(Mist.ink)
            TextField(placeholder, text: $text, axis: .vertical)
                .font(.ui(15))
                .foregroundStyle(Mist.ink)
                .lineLimit(2...8)
                .padding(14)
                .background(Mist.tile, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

#Preview {
    ShelfView()
        .environment(AppRouter())
        .modelContainer(for: [Glyph.self, SourcePhoto.self], inMemory: true)
}
