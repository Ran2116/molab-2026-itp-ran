import SwiftUI
import SwiftData

/// Four tabs (Collect, Shelf, Map, Make) with a custom glass tab bar. The app opens on Collect.
/// The SwiftData container lives here,
/// so the App file only needs `WindowGroup { ContentView() }`.
struct ContentView: View {
    @State private var router = AppRouter()

    var body: some View {
        ZStack {
            // all tabs stay alive so each keeps its place when you switch
            CollectFlowView()
                .opacity(router.tab == .collect ? 1 : 0)
                .allowsHitTesting(router.tab == .collect)
            ShelfView()
                .opacity(router.tab == .shelf ? 1 : 0)
                .allowsHitTesting(router.tab == .shelf)
            MapTabView()
                .opacity(router.tab == .map ? 1 : 0)
                .allowsHitTesting(router.tab == .map)
            MakeView()
                .opacity(router.tab == .make ? 1 : 0)
                .allowsHitTesting(router.tab == .make)
        }
        .tint(Mist.ink)
        .modifier(ToastOverlay(text: router.toast))
        .environment(router)
        .modelContainer(for: [Glyph.self, SourcePhoto.self])
    }
}

#Preview {
    ContentView()
}
