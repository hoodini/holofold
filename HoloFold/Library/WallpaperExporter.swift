import AVFoundation
import CoreGraphics
import ImageIO
import Photos
import UIKit
import UniformTypeIdentifiers
import simd

/// Renders a hologram as something iOS accepts as a wallpaper.
///
/// iOS has no way for an app to set a wallpaper or to run code inside one, so a wallpaper cannot
/// follow the eyes. These are the two kinds of movement it does allow, both chosen by the user in Settings.
enum WallpaperExporter {
    enum Kind: String, Identifiable, CaseIterable {
        /// A Live Photo: the view sways around the hologram when the phone wakes.
        case live
        /// A sharp still for iOS's own Spatial Scene effect, which moves with the tilt of the phone.
        case still
        var id: String { rawValue }
    }

    enum Failure: LocalizedError {
        case notAllowed, render
        var errorDescription: String? {
            switch self {
            case .notAllowed: String(localized: "Saving needs permission to add to Photos. You can allow it in Settings.")
            case .render: String(localized: "The wallpaper could not be made. Please try again.")
            }
        }
    }

    /// Pixels of the Duo's inner display; the outer one has nearly the same shape.
    private static let width = 1878, height = 2670
    private static let fps = 30, frames = 60

    static func save(_ exhibit: Exhibit, look: Look, as kind: Kind) async throws {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { throw Failure.notAllowed }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try await Task.detached(priority: .userInitiated) { try await render(exhibit, look: look, kind: kind, in: folder) }.value
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: files.photo, options: nil)
            if let video = files.video { request.addResource(with: .pairedVideo, fileURL: video, options: nil) }
        }
    }

    static func render(_ exhibit: Exhibit, look: Look, kind: Kind, in folder: URL) async throws -> (photo: URL, video: URL?) {
        let renderer = HoloRenderer.shared
        let content = try renderer.content(for: exhibit)
        let stage = Stage.make(size: CGSize(width: width / 3, height: height / 3), fold: nil, hingeDegrees: 180, metresPerPoint: 0.0001658)
        let identifier = UUID().uuidString

        func draw(_ frame: Int, into buffer: CVPixelBuffer) throws {
            // One full loop that starts and ends at rest, so it meets the still without a jump.
            let t = Float(frame) / Float(frames)
            let ease = t * t * (3 - 2 * t)
            let angle = ease * 2 * .pi
            let eye = stage.restEye + SIMD3(sin(angle) * 0.085, (1 - cos(angle)) * 0.022, 0)
            try renderer.render(content, stage: stage, eye: eye, look: look, time: Float(frame) / Float(fps), pixelsPerPoint: 3, to: buffer)
        }

        var still: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &still)
        guard let still else { throw Failure.render }
        try draw(0, into: still)
        let photo = folder.appending(path: "hologram.jpg")
        try write(still, to: photo, identifier: kind == .live ? identifier : nil)
        guard kind == .live else { return (photo, nil) }

        let video = folder.appending(path: "hologram.mov")
        try await write(to: video, identifier: identifier, draw: draw)
        return (photo, video)
    }

    private static func write(_ buffer: CVPixelBuffer, to url: URL, identifier: String?) throws {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let info = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info),
              let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw Failure.render }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.95]
        // Photos pairs the still with its video by this identifier; 17 is Apple's key for it.
        if let identifier { properties[kCGImagePropertyMakerAppleDictionary] = ["17": identifier] }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.render }
    }

    private static func write(to url: URL, identifier: String, draw: (Int, CVPixelBuffer) throws -> Void) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let content = AVMutableMetadataItem()
        content.keySpace = .quickTimeMetadata
        content.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier as NSString
        content.value = identifier as NSString
        content.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [content]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 24_000_000],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ])
        writer.add(input)

        // A timed marker that tells Photos which moment of the video is the still.
        let spec: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String,
        ]
        var description: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                                                                    metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &description)
        let marker = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        let markers = AVAssetWriterInputMetadataAdaptor(assetWriterInput: marker)
        writer.add(marker)

        guard writer.startWriting() else { throw writer.error ?? Failure.render }
        writer.startSession(atSourceTime: .zero)
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = "com.apple.quicktime.still-image-time" as NSString
        item.value = 0 as NSNumber
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
        markers.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: CMTime(value: CMTimeValue(frames - 1), timescale: CMTimeScale(fps)), duration: frame)))
        marker.markAsFinished()

        for i in 0..<frames {
            try Task.checkCancellation()
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? Failure.render }
                try await Task.sleep(for: .milliseconds(4))
            }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.render }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
            guard let buffer else { throw Failure.render }
            try draw(i, buffer)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))) else { throw writer.error ?? Failure.render }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure.render }
    }
}
