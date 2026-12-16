import Foundation
import UIKit

enum HologramError: LocalizedError {
    case unreadable, damaged, noModel
    var errorDescription: String? {
        switch self {
        case .unreadable: String(localized: "This file could not be opened as a photo.")
        case .damaged: String(localized: "This hologram's files are damaged. Make it again from the photo.")
        case .noModel: String(localized: "The depth model could not start. Restart the app and try again.")
        }
    }
}

/// Per-pixel measurements of a photo, four half floats each:
/// nearness (1 = closest), tear (1 = edge where the surface breaks), subject mask, nearness of the filled-in background.
struct DepthMaps {
    var width: Int
    var height: Int
    var values: [SIMD4<Float16>]

    /// The outline and average nearness of the main subject, or the whole picture when there is none.
    func subject() -> Subject {
        var columns = [Int](repeating: 0, count: width), rows = [Int](repeating: 0, count: height)
        var total = 0, sum = 0.0
        for y in 0..<height {
            for x in 0..<width where values[y * width + x].z > 0.5 {
                columns[x] += 1; rows[y] += 1; total += 1
                sum += Double(values[y * width + x].x)
            }
        }
        guard total > width * height / 500 else { return Subject() }
        /// Skips the outermost 0.4% on each side, so a few stray pixels do not stretch the outline.
        func edges(_ counts: [Int]) -> (Float, Float) {
            let spare = total / 250
            var low = 0, high = counts.count - 1, seen = 0
            while low < high { seen += counts[low]; if seen > spare { break }; low += 1 }
            seen = 0
            while high > low { seen += counts[high]; if seen > spare { break }; high -= 1 }
            return (Float(low) / Float(counts.count), Float(high + 1) / Float(counts.count))
        }
        let (left, right) = edges(columns), (top, bottom) = edges(rows)
        return Subject(left: left, right: right, top: top, bottom: bottom, nearness: Float(sum / Double(total)))
    }
}

/// A finished hologram: a folder with two pictures and the depth maps.
struct Hologram: Identifiable, Hashable {
    struct Info: Codable, Hashable {
        var created: Date
        var width: Int
        var height: Int
        var mapWidth: Int
        var mapHeight: Int
        var look = Look()
        var aspect: Float { Float(width) / Float(height) }
    }

    let folder: URL
    var info: Info
    var id: String { folder.lastPathComponent }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func url(_ name: String) -> URL { folder.appending(path: name) }

    func loadMaps() throws -> DepthMaps {
        let data = try Data(contentsOf: url("maps.bin"))
        let count = info.mapWidth * info.mapHeight
        guard count > 0, data.count == count * 8 else { throw HologramError.damaged }
        let values = [SIMD4<Float16>](unsafeUninitializedCapacity: count) { buffer, filled in
            data.copyBytes(to: UnsafeMutableRawBufferPointer(buffer))
            filled = count
        }
        return DepthMaps(width: info.mapWidth, height: info.mapHeight, values: values)
    }
}


@MainActor @Observable
final class HologramStore {
    private(set) var items: [Hologram] = []
    let root: URL

    init(root: URL = .documentsDirectory.appending(path: "Holograms")) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        items = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "info.json")),
                  let info = try? JSONDecoder().decode(Hologram.Info.self, from: data) else { return nil }
            return Hologram(folder: folder, info: info)
        }.sorted { $0.info.created > $1.info.created }
    }

    func make(from photo: Data) async throws -> Hologram {
        let folder = root.appending(path: UUID().uuidString)
        let hologram = try await Task.detached(priority: .userInitiated) {
            do { return try HologramMaker.make(from: photo, in: folder) }
            catch { try? FileManager.default.removeItem(at: folder); throw error }
        }.value
        items.insert(hologram, at: 0)
        return hologram
    }

    func setLook(_ look: Look, for hologram: Hologram) {
        guard let i = items.firstIndex(of: hologram), items[i].info.look != look else { return }
        items[i].info.look = look
        if let data = try? JSONEncoder().encode(items[i].info) { try? data.write(to: hologram.url("info.json"), options: .atomic) }
    }

    func delete(_ hologram: Hologram) {
        try? FileManager.default.removeItem(at: hologram.folder)
        items.removeAll { $0 == hologram }
    }
}
