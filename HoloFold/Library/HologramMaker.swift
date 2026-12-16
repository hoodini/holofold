import CoreGraphics
import CoreML
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
import simd

/// Turns a photo into a hologram, entirely on the phone.
enum HologramMaker {
    static func make(from data: Data, in folder: URL) throws -> Hologram {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let photo = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2048,
              ] as CFDictionary)
        else { throw HologramError.unreadable }

        let scale = 768 / Double(max(photo.width, photo.height))
        let w = max(Int(Double(photo.width) * scale), 16), h = max(Int(Double(photo.height) * scale), 16)

        var near = try nearness(of: photo, width: w, height: h)
        // Blades of grass and wires are too thin to measure and would crumble; leave them painted on what is behind.
        near = near.minimum(radius: 3).maximum(radius: 3)
        near.sharpenEdges()
        var mask = subject(of: photo, width: w, height: h) ?? near.split()
        mask.dropSpecks()
        // Step inside the outline, where the photo no longer mixes the subject with its background.
        mask = mask.minimum(radius: 1)
        mask.blur(radius: 1)
        let tear = near.tears()
        var behind = near.minimum(radius: max(w, h) / 18)
        behind.blur(radius: max(w, h) / 40); behind.blur(radius: max(w, h) / 40)

        let reach = near.maximum(radius: 4)
        var known = Plane(width: w, height: h)
        for i in known.values.indices { known.values[i] = reach.values[i] - behind.values[i] < 0.09 ? 1 : 0 }
        let back = try fill(photo, where: known)

        var packed = [SIMD4<Float16>](repeating: .zero, count: w * h)
        for i in packed.indices {
            packed[i] = SIMD4(Float16(near.values[i]), Float16(tear.values[i]), Float16(mask.values[i]), Float16(min(behind.values[i], near.values[i])))
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try save(photo, to: folder.appending(path: "front.jpg"))
        try save(back, to: folder.appending(path: "back.jpg"))
        try packed.withUnsafeBytes { try Data($0).write(to: folder.appending(path: "maps.bin")) }
        let info = Hologram.Info(created: .now, width: photo.width, height: photo.height, mapWidth: w, mapHeight: h)
        try JSONEncoder().encode(info).write(to: folder.appending(path: "info.json"))
        return Hologram(folder: folder, info: info)
    }

    // MARK: - Depth

    private static let model: MLModel? = {
        guard let url = Bundle.main.url(forResource: "DepthAnythingV2SmallF16", withExtension: "mlmodelc") else { return nil }
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #endif
        return try? MLModel(contentsOf: url, configuration: configuration)
    }()

    private static func nearness(of photo: CGImage, width: Int, height: Int) throws -> Plane {
        guard let model, let constraint = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint else { throw HologramError.noModel }
        // The model has one fixed landscape size. Squeezing a portrait photo into it keeps every pixel in use.
        let input = try MLFeatureValue(cgImage: photo, constraint: constraint,
                                       options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue])
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        guard let buffer = output.featureValue(for: "depth")?.imageBufferValue, var raw = Plane(halfFloat: buffer) else { throw HologramError.noModel }
        raw.normalise()
        return raw.resized(width: width, height: height)
    }

    /// The main subject, as a soft mask. Nil when Vision finds none (or cannot run, as in the simulator).
    private static func subject(of photo: CGImage, width: Int, height: Int) -> Plane? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: photo)
        guard (try? handler.perform([request])) != nil, let found = request.results?.first, !found.allInstances.isEmpty,
              let buffer = try? found.generateScaledMaskForImage(forInstances: found.allInstances, from: handler),
              let mask = Plane(float: buffer) else { return nil }
        return mask.resized(width: width, height: height)
    }

    // MARK: - Filling in what the subject was hiding

    /// Keeps the photo where `known` is 1 and grows the surrounding colours into the rest (push-pull pyramid).
    private static func fill(_ photo: CGImage, where known: Plane) throws -> CGImage {
        let scale = min(1, 1024 / Double(max(photo.width, photo.height)))
        let w = max(Int(Double(photo.width) * scale), 1), h = max(Int(Double(photo.height) * scale), 1)
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func context(_ p: UnsafeMutableRawPointer) -> CGContext? {
            CGContext(data: p, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        }
        guard bytes.withUnsafeMutableBytes({ p -> Bool in
            guard let c = context(p.baseAddress!) else { return false }
            c.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h)); return true
        }) else { throw HologramError.unreadable }

        let weight = known.resized(width: w, height: h)
        var level = [SIMD4<Float>](repeating: .zero, count: w * h)
        for i in level.indices {
            let a: Float = weight.values[i] > 0.99 ? 1 : 0
            level[i] = SIMD4(Float(bytes[i * 4]), Float(bytes[i * 4 + 1]), Float(bytes[i * 4 + 2]), 1) * a
        }

        var pyramid = [(w, h, level)]
        while pyramid.last!.0 > 1 || pyramid.last!.1 > 1 {
            let (pw, ph, p) = pyramid.last!
            let nw = (pw + 1) / 2, nh = (ph + 1) / 2
            var next = [SIMD4<Float>](repeating: .zero, count: nw * nh)
            for y in 0..<ph { for x in 0..<pw { next[(y / 2) * nw + x / 2] += p[y * pw + x] } }
            for i in next.indices where next[i].w > 1 { next[i] /= next[i].w }
            pyramid.append((nw, nh, next))
        }
        for k in stride(from: pyramid.count - 2, through: 0, by: -1) {
            let (cw, ch, coarse) = pyramid[k + 1]
            let (fw, fh, _) = pyramid[k]
            for y in 0..<fh {
                for x in 0..<fw {
                    let i = y * fw + x
                    let a = pyramid[k].2[i].w
                    guard a < 1 else { continue }
                    let fx = max((Float(x) + 0.5) / 2 - 0.5, 0), fy = max((Float(y) + 0.5) / 2 - 0.5, 0)
                    let x0 = min(Int(fx), cw - 1), y0 = min(Int(fy), ch - 1), x1 = min(x0 + 1, cw - 1), y1 = min(y0 + 1, ch - 1)
                    let tx = fx - Float(x0), ty = fy - Float(y0)
                    let top = coarse[y0 * cw + x0] * (1 - tx) + coarse[y0 * cw + x1] * tx
                    let bottom = coarse[y1 * cw + x0] * (1 - tx) + coarse[y1 * cw + x1] * tx
                    var c = top * (1 - ty) + bottom * ty
                    if c.w > 0 { c /= c.w }
                    pyramid[k].2[i] += c * (1 - a)
                }
            }
        }
        let result = pyramid[0].2
        for i in result.indices {
            let c = simd_clamp(result[i], SIMD4(repeating: 0), SIMD4(repeating: 255))
            bytes[i * 4] = UInt8(c.x); bytes[i * 4 + 1] = UInt8(c.y); bytes[i * 4 + 2] = UInt8(c.z)
        }
        guard let image = bytes.withUnsafeMutableBytes({ context($0.baseAddress!)?.makeImage() }) else { throw HologramError.unreadable }
        return image
    }

    static func save(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw HologramError.unreadable }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw HologramError.unreadable }
    }
}

/// A one-channel image of floats with the few filters the maker needs.
struct Plane {
    var width: Int
    var height: Int
    var values: [Float]

    init(width: Int, height: Int, values: [Float]? = nil) {
        self.width = width; self.height = height
        self.values = values ?? [Float](repeating: 0, count: width * height)
    }

    init?(halfFloat buffer: CVPixelBuffer) { self.init(buffer, as: Float16.self, format: kCVPixelFormatType_OneComponent16Half) { Float($0) } }
    init?(float buffer: CVPixelBuffer) { self.init(buffer, as: Float.self, format: kCVPixelFormatType_OneComponent32Float) { $0 } }

    private init?<T>(_ buffer: CVPixelBuffer, as: T.Type, format: OSType, _ convert: (T) -> Float) {
        guard CVPixelBufferGetPixelFormatType(buffer) == format else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        self.init(width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer))
        let row = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            let line = (base + y * row).assumingMemoryBound(to: T.self)
            for x in 0..<width { values[y * width + x] = convert(line[x]) }
        }
    }

    /// Stretches to 0...1, ignoring the most extreme 1% at each end.
    mutating func normalise() {
        let sorted = values.sorted()
        guard let first = sorted.first else { return }
        let low = sorted[sorted.count / 100], high = sorted[sorted.count - 1 - sorted.count / 100]
        guard high - low > 1e-5 else { values = values.map { _ in 0.5 }; _ = first; return }
        values = values.map { min(max(($0 - low) / (high - low), 0), 1) }
    }

    func resized(width w: Int, height h: Int) -> Plane {
        if w == width, h == height { return self }
        var out = Plane(width: w, height: h)
        for y in 0..<h {
            let fy = min(max((Float(y) + 0.5) * Float(height) / Float(h) - 0.5, 0), Float(height - 1))
            let y0 = Int(fy), y1 = min(y0 + 1, height - 1), ty = fy - Float(y0)
            for x in 0..<w {
                let fx = min(max((Float(x) + 0.5) * Float(width) / Float(w) - 0.5, 0), Float(width - 1))
                let x0 = Int(fx), x1 = min(x0 + 1, width - 1), tx = fx - Float(x0)
                let top = values[y0 * width + x0] * (1 - tx) + values[y0 * width + x1] * tx
                let bottom = values[y1 * width + x0] * (1 - tx) + values[y1 * width + x1] * tx
                out.values[y * w + x] = top * (1 - ty) + bottom * ty
            }
        }
        return out
    }

    func minimum(radius: Int) -> Plane { slide(radius) { Swift.min($0, $1) } }
    func maximum(radius: Int) -> Plane { slide(radius) { Swift.max($0, $1) } }

    private func slide(_ r: Int, _ pick: (Float, Float) -> Float) -> Plane {
        var across = self, out = self
        for y in 0..<height {
            for x in 0..<width {
                var v = values[y * width + x]
                for k in Swift.max(x - r, 0)...Swift.min(x + r, width - 1) { v = pick(v, values[y * width + k]) }
                across.values[y * width + x] = v
            }
        }
        for y in 0..<height {
            let range = Swift.max(y - r, 0)...Swift.min(y + r, height - 1)
            for x in 0..<width {
                var v = across.values[y * width + x]
                for k in range { v = pick(v, across.values[k * width + x]) }
                out.values[y * width + x] = v
            }
        }
        return out
    }

    mutating func blur(radius r: Int) {
        func pass(_ input: [Float], count: Int, length: Int, step: Int, line: Int) -> [Float] {
            var out = input
            for l in 0..<count {
                let start = l * line
                func at(_ i: Int) -> Float { input[start + min(max(i, 0), length - 1) * step] }
                var sum: Float = 0
                for i in -r...r { sum += at(i) }
                for i in 0..<length {
                    out[start + i * step] = sum / Float(2 * r + 1)
                    sum += at(i + r + 1) - at(i - r)
                }
            }
            return out
        }
        values = pass(values, count: height, length: width, step: 1, line: width)
        values = pass(values, count: width, length: height, step: width, line: 1)
    }

    /// The model draws object outlines as ramps. Push each ramp to whichever side it is nearer,
    /// so an object ends where it ends instead of stretching into its background.
    mutating func sharpenEdges(radius: Int = 4, threshold: Float = 0.12) {
        let low = minimum(radius: radius), high = maximum(radius: radius)
        for i in values.indices where high.values[i] - low.values[i] > threshold {
            values[i] = values[i] - low.values[i] < high.values[i] - values[i] ? low.values[i] : high.values[i]
        }
    }

    /// Clears patches smaller than a fiftieth of the largest one.
    mutating func dropSpecks() {
        var label = [Int](repeating: -1, count: values.count), sizes: [Int] = [], stack: [Int] = []
        for seed in values.indices where values[seed] >= 0.35 && label[seed] < 0 {
            label[seed] = sizes.count
            stack.append(seed)
            var size = 0
            while let i = stack.popLast() {
                size += 1
                let x = i % width
                for n in [x > 0 ? i - 1 : -1, x < width - 1 ? i + 1 : -1, i - width, i + width]
                where values.indices.contains(n) && values[n] >= 0.35 && label[n] < 0 {
                    label[n] = sizes.count
                    stack.append(n)
                }
            }
            sizes.append(size)
        }
        let least = (sizes.max() ?? 0) / 50
        for i in values.indices where label[i] < 0 || sizes[label[i]] < least { values[i] = 0 }
    }

    /// 1 where neighbouring pixels are too far apart in depth to belong to the same surface.
    func tears(threshold: Float = 0.1) -> Plane {
        let low = minimum(radius: 1), high = maximum(radius: 1)
        var out = self
        for i in values.indices { out.values[i] = high.values[i] - low.values[i] > threshold ? 1 : 0 }
        return out
    }

    /// Near/far split at the threshold that separates the two groups best (Otsu), softened.
    func split() -> Plane {
        var histogram = [Float](repeating: 0, count: 64)
        for v in values { histogram[Swift.min(Int(v * 63.99), 63)] += 1 }
        let total = Float(values.count)
        let mean = histogram.enumerated().reduce(Float(0)) { $0 + Float($1.offset) * $1.element } / total
        var best: (score: Float, cut: Int) = (-1, 32), w: Float = 0, sum: Float = 0
        for i in 0..<63 {
            w += histogram[i] / total
            sum += Float(i) * histogram[i] / total
            guard w > 0.02, w < 0.98 else { continue }
            let score = (mean * w - sum) * (mean * w - sum) / (w * (1 - w))
            if score > best.score { best = (score, i) }
        }
        let cut = Float(best.cut + 1) / 64
        var out = self
        for i in values.indices { out.values[i] = Swift.min(Swift.max((values[i] - cut) / 0.06 + 0.5, 0), 1) }
        return out
    }
}
