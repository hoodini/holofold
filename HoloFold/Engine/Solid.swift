import Foundation
import Metal
import MetalKit
import SwiftUI
import simd

/// A complete 3D figure that ships with the app. Unlike a photo it has sides and a back.
struct Solid: Identifiable, Hashable {
    let id: String
    let title: LocalizedStringResource
    /// Degrees to turn the model so its best side faces the viewer.
    var turn: Float = 0
    /// How far it hovers above the floor, as a fraction of its size.
    var lift: Float = 0

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static let all = [
        Solid(id: "dragon", title: "Dragon"),
        Solid(id: "newyork", title: "New York corner", turn: -28),
        Solid(id: "keeper", title: "The Light Keeper", turn: 14),
        Solid(id: "astronaut", title: "Astronaut"),
        Solid(id: "cheetah", title: "Cheetah", lift: 0.05),
        Solid(id: "manta", title: "Manta racer", turn: -42, lift: 0.14),
    ]
}

/// What the viewer is looking at.
enum Exhibit: Identifiable, Hashable {
    case photo(Hologram), solid(Solid)
    var id: String {
        switch self {
        case .photo(let hologram): hologram.id
        case .solid(let solid): solid.id
        }
    }
    var look: Look {
        switch self {
        case .photo(let hologram): hologram.info.look
        case .solid: Look(depth: 1)
        }
    }
}

/// Where a figure stands, and its size in metres.
struct SolidPlace: Equatable {
    var scale: Float
    var foot: SIMD3<Float>

    static func blend(_ a: Self, _ b: Self, _ t: Float) -> Self {
        Self(scale: a.scale + (b.scale - a.scale) * t, foot: a.foot + (b.foot - a.foot) * t)
    }

    /// The largest size at which the whole figure is still drawn on glass when seen from the resting eye.
    /// A figure that is cut off by the edge of the display stops looking as if it stands in front of it.
    static func fit(_ points: [SIMD3<Float>], angle: Float, lift: Float, stage: Stage, depth: Float) -> Self {
        let c = cos(angle), s = sin(angle)
        let turned = points.map { SIMD3<Float>($0.x * c + $0.z * s, $0.y + lift, -$0.x * s + $0.z * c) }
        let reach = turned.map(\.z).max() ?? 0, top = turned.map(\.y).max() ?? 1
        let floorDepth = stage.panels.last.map { simd_length($0.surface.upperLeft - $0.surface.lowerLeft) } ?? 0
        // How far in front of the fold, or of the flat glass, the nearest part comes.
        let front: Float = switch stage.pose {
        case .tabletop: floorDepth * (0.35 + 0.57 * depth)
        case .window: 0.008 + 0.05 * depth
        case .book: 0.02 + 0.06 * depth
        }
        // Checked from both sides too, so leaning over does not push the figure off the glass.
        let lean: [Float] = stage.pose == .window ? [-0.05, 0.05] : [-0.08, 0, 0.08]
        let views = lean.map { x in stage.panels.map { OffAxis.matrix(eye: stage.restEye + [x, 0, 0], surface: $0.surface) } }

        func foot(_ scale: Float) -> SIMD3<Float> {
            [0, stage.pose == .tabletop ? 0.0005 : -top * scale / 2, front - reach * scale]
        }
        func fits(_ scale: Float) -> Bool {
            let foot = foot(scale)
            return turned.allSatisfy { point in
                let p = SIMD4(point * scale + foot, 1)
                return views.allSatisfy { clips in
                    clips.contains { clip in
                        let q = clip * p
                        return q.w > 0 && abs(q.x) <= q.w && abs(q.y) <= q.w
                    }
                }
            }
        }
        var low: Float = 0.005, high: Float = 0.3
        for _ in 0..<14 { let middle = (low + high) / 2; if fits(middle) { low = middle } else { high = middle } }
        // Spare room for the idle sway and for looking around.
        let scale = low * 0.96
        return Self(scale: scale, foot: foot(scale))
    }
}

/// A figure's geometry and textures on the GPU.
final class SolidMesh: @unchecked Sendable {
    let solid: Solid
    let vertices, indices: MTLBuffer
    let vertexCount, indexCount: Int
    let colour, material, normal: MTLTexture
    private let hull: [SIMD3<Float>]
    private let lock = NSLock()
    private var places: [SolidPlace] = []
    private var placesKey: (stage: Stage, depth: Float)?
    private static let steps = 16

    init(_ solid: Solid, device: MTLDevice) throws {
        self.solid = solid
        guard let url = Bundle.main.url(forResource: solid.id, withExtension: "solid") else { throw HologramError.damaged }
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        let head = 24, stride = 48
        guard data.count > head, data.prefix(4) == Data("SOLD".utf8) else { throw HologramError.damaged }
        let counts = data.withUnsafeBytes { (Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)), Int($0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
        guard data.count == head + counts.0 * stride + counts.1 * 4 else { throw HologramError.damaged }
        (vertexCount, indexCount) = counts
        let made: (MTLBuffer?, MTLBuffer?, [SIMD3<Float>]) = data.withUnsafeBytes { raw in
            let base = raw.baseAddress!
            let step = max(counts.0 / 1500, 1)
            let sample = Swift.stride(from: 0, to: counts.0, by: step).map { i in
                SIMD3<Float>(raw.loadUnaligned(fromByteOffset: head + i * stride, as: Float.self),
                             raw.loadUnaligned(fromByteOffset: head + i * stride + 4, as: Float.self),
                             raw.loadUnaligned(fromByteOffset: head + i * stride + 8, as: Float.self))
            }
            return (device.makeBuffer(bytes: base + head, length: counts.0 * stride),
                    device.makeBuffer(bytes: base + head + counts.0 * stride, length: counts.1 * 4), sample)
        }
        guard let v = made.0, let i = made.1 else { throw HologramError.damaged }
        (vertices, indices, hull) = (v, i, made.2)

        let loader = MTKTextureLoader(device: device)
        func texture(_ kind: String, colour: Bool) throws -> MTLTexture {
            guard let url = Bundle.main.url(forResource: "\(solid.id)-\(kind)", withExtension: "jpg") else { throw HologramError.damaged }
            return try loader.newTexture(URL: url, options: [.SRGB: colour, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue])
        }
        colour = try texture("color", colour: true)
        material = try texture("material", colour: false)
        normal = try texture("normal", colour: false)
    }

    /// The place for any angle, blended between measured ones so the size never jumps while the figure turns.
    func place(angle: Float, stage: Stage, depth: Float) -> SolidPlace {
        lock.withLock {
            if placesKey?.stage != stage || placesKey?.depth != depth {
                placesKey = (stage, depth)
                places = (0..<Self.steps).map {
                    SolidPlace.fit(hull, angle: Float($0) / Float(Self.steps) * 2 * .pi, lift: solid.lift, stage: stage, depth: depth)
                }
            }
            let turns = angle / (2 * .pi), at = (turns - floor(turns)) * Float(Self.steps)
            let i = Int(at) % Self.steps
            return .blend(places[i], places[(i + 1) % Self.steps], at - floor(at))
        }
    }
}
