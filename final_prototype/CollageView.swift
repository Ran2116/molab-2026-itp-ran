import SwiftUI
import SwiftData

/// One letter in the collage. Keeps its chosen library piece and its random tilt,
/// so typing more text doesn't reshuffle the letters already there.
struct CollagePiece: Identifiable {
    let id = UUID()
    let char: Character
    var glyphID: PersistentIdentifier?   // which Glyph from the library (nil = missing / space)
    var rotation: Double                 // degrees
    var yOffset: CGFloat                 // fraction of letter height, for a bumpy baseline
}

/// Type text -> spelled with letters from your library, ransom-note style.
/// Tap a letter to swap it for another version. Shuffle re-picks everything.
struct CollageView: View {
    @Query private var glyphs: [Glyph]
    @Environment(AppRouter.self) private var router
    @State private var text = "HELLO"
    @State private var pieces: [CollagePiece] = []
    @State private var letterHeight: CGFloat = 64
    @State private var swapping: CollagePiece?
    @FocusState private var typing: Bool

    var body: some View {
        let lookup = Dictionary(uniqueKeysWithValues: glyphs.map { ($0.persistentModelID, $0) })

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("Type something…", text: $text, axis: .vertical)
                        .font(.title3)
                        .lineLimit(1...4)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($typing)
                        .padding(10)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                    if glyphs.isEmpty {
                        Text("Your collection is empty. Collect some letters first, then come back here.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    canvas(lookup)

                    if !missingLetters.isEmpty {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Missing: \(missingLetters.joined(separator: ", ")) — go find them!")
                                .font(.callout)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button("Collect", systemImage: "camera.viewfinder") {
                                typing = false
                                router.tab = .collect
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    HStack {
                        Image(systemName: "textformat.size.smaller")
                        Slider(value: $letterHeight, in: 36...140)
                        Image(systemName: "textformat.size.larger")
                    }
                    .foregroundStyle(.secondary)

                    Text("Tap a letter to swap it for another version.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Collage")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.spring(duration: 0.3)) { shuffleAll() }
                    } label: {
                        Label("Shuffle", systemImage: "shuffle")
                    }
                    .disabled(pieces.isEmpty)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
            }
            .onAppear { rebuild() }
            .onChange(of: text) { _, _ in rebuild() }
            .onChange(of: glyphs.count) { _, _ in rebuild() }   // library changed (new or deleted letters)
            .sheet(item: $swapping) { piece in
                SwapLetterSheet(char: piece.char,
                                options: options(for: piece.char),
                                current: piece.glyphID) { chosen in
                    if let i = pieces.firstIndex(where: { $0.id == piece.id }) {
                        pieces[i].glyphID = chosen
                    }
                }
                .presentationDetents([.medium, .large])
            }
        }
    }

    // MARK: - Canvas

    /// White "paper" with the collage on it. Lines come from the text's line breaks;
    /// long lines wrap word by word.
    private func canvas(_ lookup: [PersistentIdentifier: Glyph]) -> some View {
        VStack(alignment: .leading, spacing: letterHeight * 0.25) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                FlowLayout(spacing: letterHeight * 0.35, lineSpacing: letterHeight * 0.25) {
                    ForEach(line, id: \.first!.id) { word in
                        HStack(spacing: 2) {
                            ForEach(word) { piece in
                                pieceView(piece, lookup)
                            }
                        }
                    }
                }
                .frame(minHeight: letterHeight, alignment: .topLeading)
            }
        }
        .padding(letterHeight * 0.3)
        .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
    }

    @ViewBuilder
    private func pieceView(_ piece: CollagePiece, _ lookup: [PersistentIdentifier: Glyph]) -> some View {
        Group {
            if let id = piece.glyphID, let glyph = lookup[id], let img = UIImage(data: glyph.imageData),
               img.size.height > 0 {
                Image(uiImage: img)
                    .resizable()
                    .frame(width: letterHeight * img.size.width / img.size.height, height: letterHeight)
            } else {
                // not in the library yet
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .foregroundStyle(.gray)
                    .frame(width: letterHeight * 0.6, height: letterHeight)
                    .overlay(
                        Text(String(piece.char))
                            .font(.system(size: letterHeight * 0.45, weight: .bold, design: .monospaced))
                            .foregroundStyle(.gray)
                    )
            }
        }
        .rotationEffect(.degrees(piece.rotation))
        .offset(y: piece.yOffset * letterHeight)
        .contentShape(Rectangle())
        .onTapGesture { swapping = piece }
    }

    /// pieces -> lines -> words (spaces and line breaks become gaps, not pieces on screen)
    private var lines: [[[CollagePiece]]] {
        var result: [[[CollagePiece]]] = [[]]
        var word: [CollagePiece] = []
        func endWord() {
            if !word.isEmpty {
                result[result.count - 1].append(word)
                word = []
            }
        }
        for p in pieces {
            if p.char == "\n" {
                endWord()
                result.append([])
            } else if p.char == " " {
                endWord()
            } else {
                word.append(p)
            }
        }
        endWord()
        return result
    }

    // MARK: - Picking letters

    /// Exact case first; if there's none, the same letter in the other case.
    private func candidates(for ch: Character) -> [Glyph] {
        let s = String(ch)
        let exact = glyphs.filter { $0.character == s }
        if !exact.isEmpty { return exact }
        return glyphs.filter { $0.character.lowercased() == s.lowercased() }
    }

    /// Everything you could swap to: both cases of the letter.
    private func options(for ch: Character) -> [Glyph] {
        let s = String(ch).lowercased()
        return glyphs
            .filter { $0.character.lowercased() == s }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private func makePiece(_ ch: Character) -> CollagePiece {
        let isGlyph = ch.isLetter || ch.isNumber || ch.isPunctuation
        return CollagePiece(char: ch,
                            glyphID: isGlyph ? candidates(for: ch).randomElement()?.persistentModelID : nil,
                            rotation: Double.random(in: -7...7),
                            yOffset: CGFloat.random(in: -0.08...0.08))
    }

    /// Keep pieces that didn't change; make new ones for new/changed characters.
    private func rebuild() {
        let existing = Set(glyphs.map(\.persistentModelID))
        let chars = Array(text)
        var new: [CollagePiece] = []
        for (i, ch) in chars.enumerated() {
            if i < pieces.count, pieces[i].char == ch {
                let old = pieces[i]
                let needsGlyph = ch != " " && ch != "\n"
                let stillValid = old.glyphID.map { existing.contains($0) } ?? !needsGlyph
                new.append(stillValid ? old : makePiece(ch))   // re-pick if its glyph was deleted or was missing
            } else {
                new.append(makePiece(ch))
            }
        }
        pieces = new
    }

    private func shuffleAll() {
        pieces = Array(text).map(makePiece)
    }

    private var missingLetters: [String] {
        let missing = text.filter { ($0.isLetter || $0.isNumber) && candidates(for: $0).isEmpty }
        return Array(Set(missing.map { String($0).uppercased() })).sorted()
    }
}

// MARK: - Swap sheet

struct SwapLetterSheet: View {
    let char: Character
    let options: [Glyph]
    let current: PersistentIdentifier?
    var onPick: (PersistentIdentifier) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if options.isEmpty {
                    ContentUnavailableView("No “\(String(char))” yet",
                                           systemImage: "magnifyingglass",
                                           description: Text("Collect one from a sign and it will show up here."))
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 12)], spacing: 12) {
                            ForEach(options) { glyph in
                                let isCurrent = glyph.persistentModelID == current
                                Button {
                                    onPick(glyph.persistentModelID)
                                    dismiss()
                                } label: {
                                    VStack(spacing: 4) {
                                        if let img = UIImage(data: glyph.imageData) {
                                            Image(uiImage: img)
                                                .resizable()
                                                .scaledToFit()
                                                .frame(height: 80)
                                                .frame(maxWidth: .infinity)
                                                .padding(6)
                                                .background(Color(.secondarySystemBackground),
                                                            in: RoundedRectangle(cornerRadius: 8))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8)
                                                        .stroke(isCurrent ? Color.accentColor : .clear, lineWidth: 3)
                                                )
                                        }
                                        Text(glyph.sourceWord ?? glyph.character)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Swap “\(String(char))”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Flow layout

/// Places views left to right and wraps to a new row when the width runs out.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxW {
                y += rowH + lineSpacing
                x = 0
                rowH = 0
            }
            x += size.width + spacing
            rowH = max(rowH, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: subviews.isEmpty ? 0 : y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowH + lineSpacing
                x = bounds.minX
                rowH = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}

#Preview {
    CollageView()
        .environment(AppRouter())
        .modelContainer(for: Glyph.self, inMemory: true)
}
