import SwiftUI

@main
struct HoloFoldApp: App {
    var body: some Scene {
        WindowGroup { RootView().preferredColorScheme(.dark) }
    }
}

struct RootView: View {
    @State private var store = HologramStore()
    @State private var shown: Exhibit?

    var body: some View {
        ZStack {
            HomeView(store: store) { exhibit in withAnimation(.easeOut(duration: 0.35)) { shown = exhibit } }
                .accessibilityHidden(shown != nil)
            if let shown {
                ViewerView(exhibit: shown, store: store) { withAnimation(.easeOut(duration: 0.3)) { self.shown = nil } }
                    .id(shown.id)
                    .transition(.opacity)
            }
        }
        #if DEBUG
        .task { shown = await Debug.exhibit(in: store) ?? shown }
        #endif
    }
}

#if DEBUG
/// Launch arguments for checking the app without hands or a camera:
/// `-import <path, absolute or inside the app container>`, `-open 1`, `-solid <id>`, `-glasses 1`, `-eye x,y,z` (metres), `-style 0...2`, `-isolated 1`, `-controls 0`, `-wallpaper <folder>`.
enum Debug {
    private static var d: UserDefaults { .standard }
    static var hidesControls: Bool { d.string(forKey: "controls") == "0" }

    @MainActor static func exhibit(in store: HologramStore) async -> Exhibit? {
        setvbuf(stdout, nil, _IOLBF, 0) // so a Mac reading the console sees each line at once
        if let id = d.string(forKey: "solid"), let solid = Solid.all.first(where: { $0.id == id }) { return .solid(solid) }
        var found: Hologram?
        if let path = d.string(forKey: "import") {
            do {
                let start = Date.now
                found = try await store.make(from: Data(contentsOf: URL(filePath: path, relativeTo: .homeDirectory)))
                print("made in \(Date.now.timeIntervalSince(start)) s")
            } catch { print("import failed: \(error)") }
        } else if d.bool(forKey: "open") { found = store.items.first }
        if let found, d.bool(forKey: "wallpaper") {
            let folder = URL.documentsDirectory.appending(path: "wallpaper-test")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do { print("wallpaper: \(try await WallpaperExporter.render(.photo(found), look: found.info.look, kind: .live, in: folder))") } catch { print("wallpaper failed: \(error)") }
        }
        return found.map(Exhibit.photo)
    }

    @MainActor static func apply(to model: StageModel) {
        if let parts = d.string(forKey: "eye")?.split(separator: ",").compactMap({ Float($0) }), parts.count == 3 {
            model.eye.pinned = [parts[0], parts[1], parts[2]]
        }
        if d.object(forKey: "style") != nil { model.look.style = HoloStyle(rawValue: d.integer(forKey: "style")) ?? .natural }
        if d.bool(forKey: "glasses") { model.look.glasses = true }
        if d.object(forKey: "isolated") != nil { model.look.isolated = d.bool(forKey: "isolated") }
    }
}
#endif
