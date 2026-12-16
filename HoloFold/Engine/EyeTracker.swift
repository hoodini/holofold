import AVFoundation
import UIKit
import Vision
import simd

/// Finds the viewer's eyes with the camera on the viewer's side of the display.
/// Frames are analysed on the phone and dropped; nothing is stored or sent.
final class EyeTracker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Status: Equatable { case off, unavailable, denied, searching, tracking }

    /// Everything the camera thread needs to turn pixels into a place in space.
    struct Context {
        var stage: Stage
        /// Middle of the camera in view points, when the system reports it.
        var lens: CGPoint?
        var orientation: UIInterfaceOrientation
        var inner: Bool
    }

    var onStatus: (@MainActor (Status) -> Void)?

    private let eye: ViewerEye
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "holofold.eyes", qos: .userInteractive)
    private let lock = NSLock()
    private var context: Context?

    // Camera thread only.
    private var usingInner: Bool?
    private var fieldOfView: Float = 70
    private var openEye = OpenEye()
    private var lastStatus = Status.off
    /// Quarter turns between each camera's sensor and the usual front-camera mounting. Not documented by Apple;
    /// both were measured on an iPhone Duo. Elsewhere corrected below if faces keep appearing on their side.
    private var mounting = [true: 3, false: 0]
    private var mountingKnown = false
    private var sideways: (turns: Int, count: Int) = (0, 0)
    private var wanted = false
    #if DEBUG
    private var logged = 0.0
    #endif

    /// Average adult distance between the pupils. It is the ruler that turns pixels into metres.
    private let pupilDistance: Float = 0.063

    init(eye: ViewerEye) { self.eye = eye }

    func update(_ new: Context) {
        let displayChanged = lock.withLock {
            defer { context = new }
            return context?.inner != new.inner // also true the first time, when the display becomes known
        }
        // Opening or closing the phone swaps displays, and each display has its own camera.
        if displayChanged { queue.async { if self.wanted { self.run() } } }
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: queue.async { self.wanted = true; self.run() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                self.queue.async {
                    if granted { self.wanted = true; self.run() } else { self.report(.denied) }
                }
            }
        default: queue.async { self.report(.denied) }
        }
    }

    func stop() {
        queue.async {
            self.wanted = false
            if self.session.isRunning { self.session.stopRunning() }
            self.report(.off)
        }
    }

    private static func device(inner: Bool) -> AVCaptureDevice? {
        if #available(iOS 27.1, *) {
            let type: AVCaptureDevice.DeviceType = inner ? .builtInInnerUltraWideCamera : .builtInOuterUltraWideCamera
            let found = AVCaptureDevice.DiscoverySession(deviceTypes: [type], mediaType: .video, position: .unspecified).devices.first
            if let found { return found }
        }
        return AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInTrueDepthCamera, .builtInWideAngleCamera, .builtInUltraWideCamera],
            mediaType: .video, position: .front).devices.first
    }

    /// The 30 fps format covering the largest solid view, in the smallest size that still shows pupils clearly.
    private static func widest(of device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        func view(_ f: AVCaptureDevice.Format) -> (area: Float, width: Int32) {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            let reach = tan(f.videoFieldOfView * .pi / 360)
            return (reach * reach * Float(d.height) / Float(max(d.width, 1)), d.width)
        }
        let usable = device.formats.filter { f in
            (960...1920).contains(view(f).width)
                && CMFormatDescriptionGetMediaSubType(f.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                && f.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }
        guard let best = usable.map({ view($0).area }).max() else { return nil }
        return usable.filter { view($0).area > best * 0.98 }.min { view($0).width < view($1).width }
    }

    private func run() {
        // Until the first frame says which display is in use, there is no right camera to open.
        guard let inner = lock.withLock({ context?.inner }) else { return }
        if usingInner != inner {
            session.beginConfiguration()
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
            usingInner = nil
            guard let device = Self.device(inner: inner),
                  let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
                session.commitConfiguration()
                return report(.unavailable)
            }
            // Center Stage moves the crop to keep a face in the middle, which hides exactly the movement we measure.
            AVCaptureDevice.centerStageControlMode = .app
            AVCaptureDevice.isCenterStageEnabled = false
            session.addInput(input)
            session.sessionPreset = session.canSetSessionPreset(.hd1280x720) ? .hd1280x720 : .high
            // A phone standing on a table looks up at the viewer at a steep angle, so take the format that sees the most.
            if let widest = Self.widest(of: device), (try? device.lockForConfiguration()) != nil {
                device.activeFormat = widest
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
                device.unlockForConfiguration()
            }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else {
                session.commitConfiguration()
                return report(.unavailable)
            }
            session.addOutput(output)
            // The lens itself says how strongly it magnifies, which is more exact than the advertised field of view.
            if let connection = output.connection(with: .video), connection.isCameraIntrinsicMatrixDeliverySupported {
                connection.isCameraIntrinsicMatrixDeliveryEnabled = true
            }
            session.commitConfiguration()
            let format = device.activeFormat
            let fov = device.isGeometricDistortionCorrectionEnabled ? format.geometricDistortionCorrectedVideoFieldOfView : format.videoFieldOfView
            fieldOfView = fov > 1 ? fov : 70
            if #available(iOS 27.1, *) {
                mountingKnown = [.builtInInnerUltraWideCamera, .builtInOuterUltraWideCamera].contains(device.deviceType)
            }
            usingInner = inner
            eye.reset()
            #if DEBUG
            let shown = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            print("eyes: \(device.localizedName) inner=\(inner) fov=\(fieldOfView) size=\(shown.width)x\(shown.height)")
            #endif
        }
        if !session.isRunning { session.startRunning() }
        report(.searching)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(buffer), let context = lock.withLock({ self.context }) else { return }
        let now = CACurrentMediaTime()
        let hint = Self.orientation(for: context.orientation, turns: mounting[context.inner] ?? 0)

        let request = VNDetectFaceLandmarksRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: hint).perform([request])

        let rawWidth = Float(CVPixelBufferGetWidth(pixels)), rawHeight = Float(CVPixelBufferGetHeight(pixels))
        let tall = [.leftMirrored, .rightMirrored].contains(hint)
        let size = tall ? CGSize(width: Double(rawHeight), height: Double(rawWidth)) : CGSize(width: Double(rawWidth), height: Double(rawHeight))

        #if DEBUG
        if now - logged > 1 {
            logged = now
            print("faces: \(request.results?.map { "box=\($0.boundingBox) roll=\($0.roll ?? 0)" } ?? []) way=\(hint.rawValue) screen=\(context.orientation.rawValue) inner=\(context.inner)")
        }
        #endif

        // The picture is right for one viewer only: follow the nearest face.
        let face = request.results?.max { $0.boundingBox.width < $1.boundingBox.width }
        if let face, !mountingKnown { learnMounting(from: face.roll?.floatValue ?? 0, inner: context.inner) }
        guard let face, mountingKnown || abs(face.roll?.floatValue ?? 0) < 0.9, let landmarks = face.landmarks,
              let left = Self.centre(landmarks.leftPupil ?? landmarks.leftEye, size),
              let right = Self.centre(landmarks.rightPupil ?? landmarks.rightEye, size),
              simd_distance(left, right) > 4
        else {
            return report(.searching)
        }

        let focal = Self.focal(of: buffer) ?? rawWidth / 2 / tan(fieldOfView * .pi / 360)
        // Turning the head brings the pupils closer together in the picture without moving it away.
        let turn = max(cos(face.yaw?.floatValue ?? 0), 0.5)
        let distance = min(max(focal * pupilDistance * turn / simd_distance(left, right), 0.12), 1.2)
        // With one eye closed the picture must be right for the other one, not for the point between them.
        let share = openEye(left: Self.openness(landmarks.leftEye, size), right: Self.openness(landmarks.rightEye, size))
        let middle = left + (right - left) * share
        #if DEBUG
        if now == logged {
            print("sight: focal=\(focal) advertised=\(rawWidth / 2 / tan(fieldOfView * .pi / 360)) distance=\(distance) share=\(share) open=\(Self.openness(landmarks.leftEye, size)) \(Self.openness(landmarks.rightEye, size))")
        }
        #endif
        let x = (middle.x - Float(size.width) / 2) / focal * distance
        let y = (middle.y - Float(size.height) / 2) / focal * distance // Vision counts from the bottom

        let full = context.stage.panels.reduce(CGRect.null) { $0.union($1.frame) }
        let lens = context.lens ?? CGPoint(x: full.midX, y: 12)
        guard let mount = context.stage.locate(lens) else { return }
        let position = mount.position + mount.surface.right * x + mount.surface.up * y + mount.surface.normal * distance
        eye.cameraSaw(position, at: now)
        report(.tracking)
    }

    /// A third of a second of faces lying the same way means the sensor is turned, not the viewer.
    private func learnMounting(from roll: Float, inner: Bool) {
        let turns = (Int((roll / (.pi / 2)).rounded()) + 4) % 4
        sideways = turns == sideways.turns ? (turns, sideways.count + 1) : (turns, 1)
        guard turns != 0, sideways.count >= 10 else { return }
        mounting[inner] = ((mounting[inner] ?? 0) + turns) % 4
        sideways = (0, 0)
        eye.reset()
    }

    /// Mirrored, so moving right moves the face right. `turns` = 0 is the usual front-camera mounting.
    private static func orientation(for interface: UIInterfaceOrientation, turns: Int) -> CGImagePropertyOrientation {
        let around: [CGImagePropertyOrientation] = [.leftMirrored, .upMirrored, .rightMirrored, .downMirrored]
        let usual = switch interface {
        case .landscapeLeft: 1
        case .portraitUpsideDown: 2
        case .landscapeRight: 3
        default: 0
        }
        return around[(usual + turns) % 4]
    }

    /// Focal length in pixels, as reported with the frame.
    private static func focal(of buffer: CMSampleBuffer) -> Float? {
        guard let data = CMGetAttachment(buffer, key: kCMSampleBufferAttachmentKey_CameraIntrinsicMatrix, attachmentModeOut: nil) as? Data,
              data.count >= MemoryLayout<matrix_float3x3>.size else { return nil }
        let length = data.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        return length > 1 ? length : nil
    }

    /// Area of the eye's outline compared with its length: small when the eyelids are closed, whatever the distance.
    private static func openness(_ region: VNFaceLandmarkRegion2D?, _ size: CGSize) -> Float {
        guard let points = region?.pointsInImage(imageSize: size), points.count > 3 else { return 0 }
        var area = 0.0, length = 0.0
        for (i, p) in points.enumerated() {
            let q = points[(i + 1) % points.count]
            area += p.x * q.y - q.x * p.y
            for other in points { length = max(length, hypot(p.x - other.x, p.y - other.y)) }
        }
        return length > 0 ? Float(abs(area) / 2 / (length * length)) : 0
    }

    private static func centre(_ region: VNFaceLandmarkRegion2D?, _ size: CGSize) -> SIMD2<Float>? {
        guard let points = region?.pointsInImage(imageSize: size), !points.isEmpty else { return nil }
        return points.reduce(SIMD2<Float>.zero) { $0 + SIMD2(Float($1.x), Float($1.y)) } / Float(points.count)
    }

    private func report(_ status: Status) {
        guard status != lastStatus else { return }
        lastStatus = status
        Task { @MainActor in self.onStatus?(status) }
    }
}
