import SwiftUI
import SwiftData
import MapKit

// MARK: - Shelf (tab)

enum ShelfMode: String, CaseIterable {
    case letters = "Letters"
    case colors = "Colors"
    case photos = "Photos"
}

/// The Shelf: A–Z tiles (or the original photos). Tap a letter → its page → one letter's detail.
struct ShelfView: View {
    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]
    @Query(sort: \SourcePhoto.createdAt, order: .reverse) private var photos: [SourcePhoto]
    @Environment(AppRouter.self) private var router
    @State private var path: [Route] = []
    @State private var mode: ShelfMode = .letters
    @State private var filter: String?          // a style tag, nil = all letters
    @State private var selectedColor: String?   // the colour shown on the Colors view
    @State private var backdrop: UIImage?

    static let alphabet = (65...90).map { String(UnicodeScalar($0)!) }   // "A"..."Z"

    /// Tags that at least one letter has: type families first (serif, script…), then how it's made.
    private var availableTags: [String] {
        let present = Set(glyphs.flatMap(\.tags))
        return (LetterTags.styles + LetterTags.makes).filter { present.contains($0) }
    }

    /// The chosen filter, if it still exists.
    private var activeFilter: String? {
        guard let filter, availableTags.contains(filter) else { return nil }
        return filter
    }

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
        guard let f = activeFilter else { return glyphs }
        return glyphs.filter { $0.tags.contains(f) }
    }

    private var byShelf: [String: [Glyph]] { Dictionary(grouping: shown, by: \.shelf) }

    /// A–Z always; "0–9" and "#" only if something is in them.
    private var shelves: [String] {
        Self.alphabet + ["0–9", "#"].filter { byShelf[$0]?.isEmpty == false }
    }

    private var foundCount: Int { Self.alphabet.filter { byShelf[$0]?.isEmpty == false }.count }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PageHeader(title: "Shelf",
                               detail: headerDetail)
                    MistSegmented(selection: $mode, options: ShelfMode.allCases) { $0.rawValue }

                    if mode == .letters && !availableTags.isEmpty {
                        filterChips
                    }

                    if glyphs.isEmpty {
                        emptyState
                    } else {
                        switch mode {
                        case .letters: lettersGrid
                        case .colors: colorsView
                        case .photos: photosGrid
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            .background { MistBackground(photo: backdrop) }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) { MistTabBar() }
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
        // back from collecting: show the letters grid from the top
        // sent back here (after collecting or making vectors): Letters · All, from the top
        .onChange(of: router.shelfReset) { _, _ in
            path = []
            mode = .letters
            filter = nil
        }
    }

    private var lettersGrid: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5), spacing: 10) {
                ForEach(shelves, id: \.self) { key in
                    let items = byShelf[key] ?? []
                    NavigationLink(value: Route.letter(key, filter: activeFilter)) {
                        LetterTile(letter: key, glyph: items.first, count: items.count,
                                   highlighted: items.contains { router.justCollected.contains($0.persistentModelID) })
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    /// All · Hand-painted · Neon · Serif … (only tags your letters actually have)
    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(nil, "All")
                ForEach(availableTags, id: \.self) { chip($0, LetterTags.label($0)) }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }

    private func chip(_ tag: String?, _ title: String) -> some View {
        let on = activeFilter == tag
        return Button {
            withAnimation(.snappy(duration: 0.2)) { filter = tag }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? Color.white : Mist.ink)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(on ? Mist.ink : Color.white.opacity(0.5), in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(on ? 0 : 0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var headerDetail: String {
        switch mode {
        case .letters: return "\(foundCount) of 26 letters"
        case .colors: return "\(availableColors.count) colour\(availableColors.count == 1 ? "" : "s")"
        case .photos: return "\(photos.count) photo\(photos.count == 1 ? "" : "s")"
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
            if availableColors.isEmpty {
                Text("Colours appear here as you collect letters.")
                    .font(.system(size: 15))
                    .foregroundStyle(Mist.muted)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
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
                            GlyphCard(glyph: g, showVector: false, caption: g.character)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    /// "● Red", "● Yellow"… a colour name with a small swatch.
    private func colorChip(_ name: String, on: Bool) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { selectedColor = name }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(hex: LetterColors.swatch(name)))
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1))
                    .frame(width: 10, height: 10)
                Text(name.capitalized)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(on ? Color.white : Mist.ink)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(on ? Mist.ink : Color.white.opacity(0.5), in: Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(on ? 0 : 0.7), lineWidth: 1))
        }
        .buttonStyle(.plain)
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
            Text("Collect letters from a sign, a package or a receipt, and they'll show up here.")
                .font(.system(size: 15))
                .foregroundStyle(Mist.muted)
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
        Color.clear
            .aspectRatio(0.78, contentMode: .fit)
            .overlay { StoredPhotoImage(data: photo.imageData, maxPixel: 600) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(photo.glyphs.count) letter\(photo.glyphs.count == 1 ? "" : "s")")
                        .font(.serif(22))
                    Text(photo.placeName ?? photo.createdAt.formatted(.dateTime.month().day()))
                        .font(.system(size: 12))
                        .opacity(0.85)
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 6)
            .contentShape(RoundedRectangle(cornerRadius: 20))
    }
}

// MARK: - Pages shared by Shelf and Map

/// Builds the page for a Route. Used by both tabs' navigation stacks.
struct RouteDestination: View {
    let route: Route
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        switch route {
        case .letter(let key, let filter, let color):
            LetterPageView(shelf: key, filter: filter, color: color)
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
    var filter: String? = nil   // only letters with this style tag
    var color: String? = nil    // only letters of this colour family

    @Query(sort: \Glyph.createdAt, order: .reverse) private var glyphs: [Glyph]
    @Environment(\.modelContext) private var modelContext
    @Environment(AppRouter.self) private var router

    private var items: [Glyph] {
        glyphs.filter {
            $0.shelf == shelf && (filter == nil || $0.tags.contains(filter!)) && (color == nil || $0.colorName == color)
        }
    }

    private var filterNote: String {
        [filter.map { LetterTags.label($0) }, color?.capitalized].compactMap { $0 }.map { " · \($0)" }.joined()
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
                        Text("Look for “\(shelf)” on a sign, a package or a receipt.")
                            .font(.system(size: 15))
                            .foregroundStyle(Mist.muted)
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
        case letter = "Letter"
        case vector = "Vector"
    }

    @State private var look: Look = .letter
    @State private var renaming = false
    @State private var newCharacter = ""
    @State private var confirmDelete = false
    @State private var vectorPNG: Data?        // ready-made PNG of the vector, for Export
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    private var looks: [Look] { Look.allCases }
    private var fileName: String { "letter-\(glyph.character)" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero
                    .frame(maxWidth: .infinity)
                    .frame(height: 360)
                    .background(Mist.tile)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(alignment: .bottom) {
                        MistSegmented(selection: $look, options: looks) { $0.rawValue }
                            .padding(.bottom, 12)
                    }
                    .animation(.snappy(duration: 0.25), value: look)

                // the letter itself; tap to fix it if it was read wrong
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        newCharacter = glyph.character
                        renaming = true
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(glyph.character)
                                .font(.serif(56))
                                .foregroundStyle(Mist.ink)
                            Image(systemName: "pencil")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Mist.muted)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Change letter")

                    Text(metaLine)
                        .font(.system(size: 15))
                        .foregroundStyle(Mist.muted)
                    if let line = glyph.styleLine {
                        Text(line)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Mist.ink)
                    }
                }

                if let photo = glyph.photo {
                    fromPhoto(photo)
                }

                if let lat = glyph.latitude, let lon = glyph.longitude {
                    miniMap(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                }

                NoteField(placeholder: "Add a note about this letter…",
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
                Label(glyph.vector == nil ? "Make vector" : "Edit vector", systemImage: "scribble.variable")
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
            GlyphArt(glyph: glyph)
                .padding(.horizontal, 40)
                .padding(.top, 36)
                .padding(.bottom, 76)
        case .vector:
            if glyph.vector != nil {
                GlyphArt(glyph: glyph, preferVector: true)
                    .padding(.horizontal, 48)
                    .padding(.top, 44)
                    .padding(.bottom, 84)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.white)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 28))
                    Text("No vector yet")
                        .font(.serif(20))
                }
                .foregroundStyle(Mist.muted)
                .padding(.bottom, 40)
            }
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if let word = glyph.sourceWord { parts.append("From “\(word)”") }
        parts.append(glyph.createdAt.formatted(.dateTime.month().day().year()))
        return parts.joined(separator: " · ")
    }

    /// The letters cut from the same photo (this one outlined); See photo opens the original.
    private func fromPhoto(_ photo: SourcePhoto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("From this photo")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Mist.ink)
                Spacer()
                NavigationLink(value: Route.photo(photo.persistentModelID)) {
                    Text("See photo")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Mist.muted)
                }
            }

            siblingStrip(photo)
        }
    }

    /// Other letters cut from the same photo.
    private func siblingStrip(_ photo: SourcePhoto) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(photo.lettersInOrder) { g in
                        let isMe = g.persistentModelID == glyph.persistentModelID
                        NavigationLink(value: Route.glyph(g.persistentModelID)) {
                            Color.clear
                                .frame(width: 46, height: 56)
                                .overlay { GlyphArt(glyph: g, fill: true) }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    if isMe {
                                        RoundedRectangle(cornerRadius: 10).stroke(Mist.ink, lineWidth: 2)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(isMe)
                    }
                }
                .padding(2)
            }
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
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .allowsHitTesting(false)

            if let place = glyph.placeName {
                Label(place, systemImage: "mappin.and.ellipse")
                    .font(.system(size: 14))
                    .foregroundStyle(Mist.muted)
                    .lineLimit(2)
            }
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
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Mist.ink)
                .frame(width: 36, height: 36)
                .glass(Circle())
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
                        .font(.system(size: 15))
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
                    Label("Make vectors · \(notVector.count)", systemImage: "scribble.variable")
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
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Mist.ink)
                        .frame(width: 36, height: 36)
                        .glass(Circle())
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
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Mist.ink)
            TextField(placeholder, text: $text, axis: .vertical)
                .font(.system(size: 15))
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
