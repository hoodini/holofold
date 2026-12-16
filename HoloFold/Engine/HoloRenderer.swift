import Metal
import MetalKit
import UIKit
import simd

enum HoloStyle: Int, CaseIterable, Identifiable, Codable {
    case natural, hologram, particles
    var id: Int { rawValue }
}

/// What the viewer chose for one hologram.
struct Look: Hashable, Codable {
    var style = HoloStyle.natural
    /// Show only the subject, floating on black.
    var isolated = false
    var depth: Float = 0.7
    /// Two views, one for each eye, for red and cyan glasses. The only way this display can show true stereo.
    var glasses = false

    init(style: HoloStyle = .natural, isolated: Bool = false, depth: Float = 0.7, glasses: Bool = false) {
        (self.style, self.isolated, self.depth, self.glasses) = (style, isolated, depth, glasses)
    }

    /// Holograms saved by an earlier version have no `glasses`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        style = try c.decode(HoloStyle.self, forKey: .style)
        isolated = try c.decode(Bool.self, forKey: .isolated)
        depth = try c.decode(Float.self, forKey: .depth)
        glasses = try c.decodeIfPresent(Bool.self, forKey: .glasses) ?? false
    }
}

/// Anything the renderer can show.
enum HoloContent {
    case photo(HoloTextures), solid(SolidMesh)
}

/// A hologram's pictures on the GPU.
struct HoloTextures {
    let front: MTLTexture
    let back: MTLTexture
    let maps: MTLTexture
    let aspect: Float
    let subject: Subject
}

/// Draws a hologram on any stage, on screen or into an image.
final class HoloRenderer: @unchecked Sendable {
    static let shared = HoloRenderer()
    static let samples = 4
    static let colour = MTLPixelFormat.bgra8Unorm_srgb
    static let depth = MTLPixelFormat.depth32Float

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// One set of pipelines per colour mask: everything, red only (left eye), green and blue only (right eye).
    private struct Pipelines { let mesh, points, dust, floor, wash, body, growing, mirror, bodyPoints, shadow, room, gate, pool: MTLRenderPipelineState }
    private let pipelines: [Pipelines]
    private let solid, see: MTLDepthStencilState
    private let columns = 300
    private let lock = NSLock()
    private var grids: [Int: (triangles: MTLBuffer, triangleCount: Int, dots: MTLBuffer, dotCount: Int)] = [:]

    private struct Uniforms {
        var clip: simd_float4x4
        var rest, eye, size, base, range, flags, extra, ring: SIMD4<Float>
    }

    private struct SolidUniforms {
        var clip, model: simd_float4x4
        var eye, info, floor, room, gate, glass: SIMD4<Float>
    }

    private init() {
        // Every iPhone and simulator this app runs on has Metal; without it there is nothing to show.
        let gpu = MTLCreateSystemDefaultDevice()!
        device = gpu
        queue = gpu.makeCommandQueue()!
        let source = try! String(contentsOf: Bundle.main.url(forResource: "Hologram.metal", withExtension: "txt")!, encoding: .utf8)
        let library = try! gpu.makeLibrary(source: source, options: nil)

        func pipeline(_ vertex: String, _ fragment: String, _ mask: MTLColorWriteMask, building: Bool = false, opaque: Bool = false) -> MTLRenderPipelineState {
            let constants = MTLFunctionConstantValues()
            withUnsafeBytes(of: building) { constants.setConstantValue($0.baseAddress!, type: .bool, index: 0) }
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = try! library.makeFunction(name: fragment, constantValues: constants)
            d.rasterSampleCount = Self.samples
            d.depthAttachmentPixelFormat = Self.depth
            let c = d.colorAttachments[0]!
            c.pixelFormat = Self.colour
            c.writeMask = mask
            // Premultiplied: alpha 1 covers, alpha 0 adds light.
            c.isBlendingEnabled = !opaque
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try! gpu.makeRenderPipelineState(descriptor: d)
        }
        pipelines = [MTLColorWriteMask.all, .red, [.green, .blue]].map { mask in
            Pipelines(mesh: pipeline("meshVertex", "meshFragment", mask), points: pipeline("pointVertex", "pointFragment", mask),
                      dust: pipeline("dustVertex", "dustFragment", mask), floor: pipeline("floorVertex", "floorFragment", mask),
                      wash: pipeline("washVertex", "washFragment", mask), body: pipeline("solidVertex", "solidFragment", mask, opaque: true),
                      growing: pipeline("solidVertex", "solidFragment", mask, building: true), mirror: pipeline("solidVertex", "solidFragment", mask),
                      bodyPoints: pipeline("solidPointVertex", "pointFragment", mask), shadow: pipeline("solidVertex", "shadowFragment", mask),
                      room: pipeline("roomVertex", "roomFragment", mask), gate: pipeline("gateVertex", "gateFragment", mask), pool: pipeline("poolVertex", "poolFragment", mask))
        }

        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .lessEqual
        d.isDepthWriteEnabled = true
        solid = device.makeDepthStencilState(descriptor: d)!
        d.isDepthWriteEnabled = false
        see = device.makeDepthStencilState(descriptor: d)!
    }

    private func grid(rows: Int) -> (triangles: MTLBuffer, triangleCount: Int, dots: MTLBuffer, dotCount: Int) {
        lock.withLock {
            if let made = grids[rows] { return made }
            var triangles: [UInt32] = [], dots: [UInt32] = []
            triangles.reserveCapacity(columns * rows * 6)
            let stride = UInt32(columns + 1)
            for y in 0..<UInt32(rows) {
                for x in 0..<UInt32(columns) {
                    let a = y * stride + x
                    triangles += [a, a + stride, a + 1, a + 1, a + stride, a + stride + 1]
                    if x % 2 == 0, y % 2 == 0 { dots.append(a + (y % 4 == 0 ? 1 : 0)) }
                }
            }
            let made = (device.makeBuffer(bytes: triangles, length: triangles.count * 4)!, triangles.count,
                        device.makeBuffer(bytes: dots, length: dots.count * 4)!, dots.count)
            grids[rows] = made
            return made
        }
    }

    /// - Parameter pixelsPerPoint: scale between `stage` frames and the render target.
    func draw(_ content: HoloContent, stage: Stage, eye: SIMD3<Float>, look: Look, spin: Float = 0, reveal: Float, time: Float,
              pixelsPerPoint: CGFloat, into encoder: MTLRenderCommandEncoder) {
        // With glasses, each eye gets its own half of the depth range, so one pass is enough for both.
        let halfGap = SIMD3<Float>(0.0315, 0, 0)
        let views: [(eye: SIMD3<Float>, set: Pipelines, near: Double, far: Double)] = look.glasses
            ? [(eye - halfGap, pipelines[1], 0.5, 1), (eye + halfGap, pipelines[2], 0, 0.5)] : [(eye, pipelines[0], 0, 1)]
        for view in views {
            switch content {
            case .photo(let holo):
                draw(holo, stage: stage, eye: view.eye, look: look, reveal: reveal, time: time, pixelsPerPoint: pixelsPerPoint,
                     set: view.set, near: view.near, far: view.far, into: encoder)
            case .solid(let mesh):
                draw(mesh, stage: stage, eye: view.eye, look: look, spin: spin, reveal: reveal, time: time, pixelsPerPoint: pixelsPerPoint,
                     set: view.set, near: view.near, far: view.far, into: encoder)
            }
        }
    }

    /// Sets the part of the target a panel covers, and the slice of the depth range to use.
    private func aim(_ encoder: MTLRenderCommandEncoder, _ f: CGRect, _ near: Double, _ far: Double) {
        encoder.setViewport(MTLViewport(originX: f.minX, originY: f.minY, width: f.width, height: f.height, znear: near, zfar: far))
    }

    private func draw(_ mesh: SolidMesh, stage: Stage, eye: SIMD3<Float>, look: Look, spin: Float, reveal: Float, time: Float,
                      pixelsPerPoint: CGFloat, set: Pipelines, near: Double, far: Double, into encoder: MTLRenderCommandEncoder) {
        let base = mesh.solid.turn * .pi / 180 + spin
        // Placed for the angle the viewer chose; the idle sway must not make it breathe in size.
        let place = mesh.place(angle: base, stage: stage, depth: look.depth)
        let angle = base + SolidPlace.swing * sin(time * 0.5)
        let table = stage.pose == .tabletop
        let gate = SolidPlace.gate(stage)
        let hover = mesh.solid.lift * place.scale * (1 + (mesh.solid.lift > 0 ? 0.25 * sin(time * 1.3) : 0))
        let c = cos(angle) * place.scale, s = sin(angle) * place.scale
        let model = simd_float4x4(columns: ([c, 0, -s, 0], [0, place.scale, 0, 0], [s, 0, c, 0], SIMD4(place.foot + [0, hover, 0], 1)))
        let middle = (near + far) / 2
        for panel in stage.panels {
            let f = panel.frame.applying(CGAffineTransform(scaleX: pixelsPerPoint, y: pixelsPerPoint)).integral
            guard f.width >= 1, f.height >= 1 else { continue }
            encoder.setScissorRect(MTLScissorRect(x: Int(f.minX), y: Int(f.minY), width: Int(f.width), height: Int(f.height)))
            var u = SolidUniforms(clip: OffAxis.matrix(eye: eye, surface: panel.surface), model: model, eye: SIMD4(eye, 1),
                                  info: [time, reveal, Float(look.style.rawValue), look.glasses ? 1 : 0],
                                  floor: [place.foot.y, place.foot.z, place.scale, 0],
                                  room: [gate.x, gate.y, gate.z, table ? 1 : 0], gate: gate,
                                  glass: SIMD4(table ? stage.panels[0].surface.up : [0, 1, 0], table ? 1 : 0))
            func send(_ pass: Float) {
                u.floor.w = pass
                encoder.setVertexBytes(&u, length: MemoryLayout<SolidUniforms>.stride, index: 0)
                encoder.setFragmentBytes(&u, length: MemoryLayout<SolidUniforms>.stride, index: 0)
            }
            encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 1)
            for (i, texture) in [mesh.colour, mesh.material, mesh.normal].enumerated() {
                encoder.setVertexTexture(texture, index: i)
                encoder.setFragmentTexture(texture, index: i)
            }
            func figure(_ state: MTLRenderPipelineState) {
                encoder.setRenderPipelineState(state)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32, indexBuffer: mesh.indices, indexBufferOffset: 0)
            }
            func body(mirrored: Bool) {
                encoder.setDepthStencilState(solid)
                if look.style == .particles {
                    encoder.setRenderPipelineState(set.bodyPoints)
                    encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: mesh.vertexCount)
                } else { figure(reveal < 1 ? set.growing : mirrored ? set.mirror : set.body) }
            }

            // Far half of the range: the room and the mirror image in the floor.
            aim(encoder, f, middle, far)
            send(0)
            encoder.setDepthStencilState(see)
            encoder.setRenderPipelineState(set.room)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 30)
            send(1)
            body(mirrored: true)
            // Next quarter: the glass around the opening, and the light and the shadow on the floor.
            let front = (near + middle) / 2
            aim(encoder, f, front, middle)
            send(0)
            encoder.setDepthStencilState(solid)
            encoder.setRenderPipelineState(set.gate)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.setDepthStencilState(see)
            encoder.setRenderPipelineState(set.pool)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            send(2)
            figure(set.shadow)
            // Nearest quarter: the figure itself. Even a part that reaches behind the glass must not vanish behind its edge.
            aim(encoder, f, near, front)
            send(0)
            body(mirrored: false)
        }
    }

    private func draw(_ holo: HoloTextures, stage: Stage, eye: SIMD3<Float>, look: Look, reveal: Float, time: Float,
                      pixelsPerPoint: CGFloat, set: Pipelines, near: Double, far: Double, into encoder: MTLRenderCommandEncoder) {
        let middle = (near + far) / 2
        let placement = Placement.make(stage: stage, aspect: holo.aspect, depth: look.depth, subject: look.isolated ? holo.subject : nil)
        let rows = min(max(Int((Float(columns) / holo.aspect).rounded()), 40), 900)
        let grid = grid(rows: rows)
        let table = stage.pose == .tabletop
        let spacing = placement.size.x / Float(columns) * 2
        let fullWidth = stage.panels.reduce(CGRect.null) { $0.union($1.frame) }.width
        let pixelsPerMetre = Float(fullWidth * pixelsPerPoint) / stage.width
        // Light at the subject's feet: centre x and z, half width and half depth.
        let ring = SIMD4<Float>(0, placement.bottomCentre.z, min(max((holo.subject.right - holo.subject.left) * placement.size.x * 0.62, 0.02), stage.width * 0.46), 0.027)
        let pose: Float = stage.pose == .window ? 0 : table ? 1 : 2

        for panel in stage.panels {
            let f = panel.frame.applying(CGAffineTransform(scaleX: pixelsPerPoint, y: pixelsPerPoint)).integral
            guard f.width >= 1, f.height >= 1 else { continue }
            aim(encoder, f, near, far)
            encoder.setScissorRect(MTLScissorRect(x: Int(f.minX), y: Int(f.minY), width: Int(f.width), height: Int(f.height)))

            var u = Uniforms(
                clip: OffAxis.matrix(eye: eye, surface: panel.surface),
                rest: SIMD4(stage.restEye, 1), eye: SIMD4(eye, 1),
                size: [placement.size.x, placement.size.y, Float(columns), Float(rows)],
                base: SIMD4(placement.bottomCentre, spacing * pixelsPerMetre * 1.15),
                range: [placement.back, placement.front, reveal, time],
                flags: [0, Float(look.style.rawValue), look.isolated ? 1 : 0, pose],
                extra: [0, 1, stage.width, stage.height],
                ring: ring)

            func send() {
                encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            }
            for (i, texture) in [holo.front, holo.maps, holo.back].enumerated() {
                encoder.setVertexTexture(texture, index: i)
                encoder.setFragmentTexture(texture, index: i)
            }
            func picture() {
                send()
                encoder.setDepthStencilState(solid)
                if look.style == .particles {
                    encoder.setRenderPipelineState(set.points)
                    encoder.drawIndexedPrimitives(type: .point, indexCount: grid.dotCount, indexType: .uint32, indexBuffer: grid.dots, indexBufferOffset: 0)
                } else {
                    encoder.setRenderPipelineState(set.mesh)
                    encoder.drawIndexedPrimitives(type: .triangle, indexCount: grid.triangleCount, indexType: .uint32, indexBuffer: grid.triangles, indexBufferOffset: 0)
                }
            }

            send()
            encoder.setDepthStencilState(see)
            if look.isolated {
                encoder.setRenderPipelineState(set.wash)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if table {
                // The floor mirrors the picture. It gets the far half of the depth range, so the real picture always covers it.
                aim(encoder, f, middle, far)
                u.extra.x = 1
                picture()
                u.extra.x = 0
                send()
                aim(encoder, f, near, middle)
                encoder.setDepthStencilState(see)
                encoder.setRenderPipelineState(set.floor)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            }
            if !look.isolated, look.style != .particles {
                u.flags.x = 1
                picture()
                u.flags.x = 0
            }
            picture()
            encoder.setDepthStencilState(see)
            encoder.setRenderPipelineState(set.dust)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: look.isolated ? 140 : 70)
        }
    }

    // MARK: - Textures and stills

    func content(for exhibit: Exhibit) throws -> HoloContent {
        switch exhibit {
        case .photo(let hologram): .photo(try textures(for: hologram))
        case .solid(let solid): .solid(try SolidMesh(solid, device: device))
        }
    }

    private func textures(for hologram: Hologram) throws -> HoloTextures {
        let loader = MTKTextureLoader(device: device)
        let options: [MTKTextureLoader.Option: Any] = [.SRGB: true, .generateMipmaps: true, .textureStorageMode: MTLStorageMode.private.rawValue]
        let maps = try hologram.loadMaps()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: maps.width, height: maps.height, mipmapped: false)
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { throw HologramError.damaged }
        maps.values.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, maps.width, maps.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: maps.width * 8)
        }
        return HoloTextures(front: try loader.newTexture(URL: hologram.url("front.jpg"), options: options),
                            back: try loader.newTexture(URL: hologram.url("back.jpg"), options: options),
                            maps: texture, aspect: hologram.info.aspect, subject: maps.subject())
    }

    /// Renders one frame off screen into a BGRA pixel buffer the caller owns.
    func render(_ content: HoloContent, stage: Stage, eye: SIMD3<Float>, look: Look, time: Float,
                pixelsPerPoint: CGFloat, to buffer: CVPixelBuffer) throws {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        func target(_ format: MTLPixelFormat, samples: Int, storage: MTLStorageMode, usage: MTLTextureUsage) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.sampleCount = samples
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.storageMode = storage
            d.usage = usage
            return device.makeTexture(descriptor: d)
        }
        guard let colour = target(Self.colour, samples: Self.samples, storage: .private, usage: .renderTarget),
              let depth = target(Self.depth, samples: Self.samples, storage: .private, usage: .renderTarget),
              let resolved = target(Self.colour, samples: 1, storage: .shared, usage: [.renderTarget, .shaderRead]),
              let commands = queue.makeCommandBuffer() else { throw HologramError.damaged }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = colour
        pass.colorAttachments[0].resolveTexture = resolved
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw HologramError.damaged }
        draw(content, stage: stage, eye: eye, look: look, reveal: 1, time: time, pixelsPerPoint: pixelsPerPoint, into: encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw HologramError.damaged }
        resolved.getBytes(base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    }
}
