import CoreMotion
import Foundation
import QuartzCore
import simd

/// Decides where the viewer's eye is, from the best source available right now:
/// the camera, then a finger, then the tilt of the phone, then a slow sway.
/// Written from the main and camera threads, read by the renderer every frame.
final class ViewerEye: @unchecked Sendable {
    enum Source: Equatable { case camera, touch, tilt, sway }

    private let lock = NSLock()
    private let motion = CMMotionManager()
    private var filter = EyeFilter()
    private var camera: (eye: SIMD3<Float>, time: Double)?
    private var touch: SIMD2<Float>?
    private var neutral: simd_quatd?
    private var current: SIMD3<Float>?
    private var lastFrame = 0.0
    /// Fixed eye for screenshots and tests.
    var pinned: SIMD3<Float>?

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1 / 60
        motion.startDeviceMotionUpdates()
    }

    func stop() { motion.stopDeviceMotionUpdates() }

    func cameraSaw(_ eye: SIMD3<Float>, at time: Double) {
        lock.withLock { camera = (filter(eye, at: time), time) }
    }

    /// `offset` is -1...1 in both directions; nil when the finger lifts.
    func touched(_ offset: SIMD2<Float>?) { lock.withLock { touch = offset } }

    /// The pose changed, so old measurements describe a different space.
    func reset() { lock.withLock { camera = nil; filter.reset(); current = nil; neutral = nil } }

    func step(stage: Stage, now: Double) -> (eye: SIMD3<Float>, source: Source) {
        lock.withLock {
            if let pinned { return (pinned, .camera) }
            let dt = Float(min(max(now - lastFrame, 0), 0.1))
            lastFrame = now
            let (target, source) = self.target(stage: stage, now: now)
            let start = current ?? stage.restEye
            // The camera is already filtered, so it only needs to be spread between its 30 updates a second.
            let rate: Float = source == .camera ? 28 : 7
            let eye = start + (target - start) * (1 - exp(-rate * dt))
            current = eye
            return (eye, source)
        }
    }

    private func target(stage: Stage, now: Double) -> (SIMD3<Float>, Source) {
        let rest = stage.restEye
        if let touch { return (rest + [touch.x * 0.16, touch.y * 0.13, 0], .touch) }
        if let camera, now - camera.time < 0.7 { return (camera.eye, .camera) }
        // On a table the phone does not move, so tilt says nothing there.
        if stage.pose != .tabletop, let q = motion.deviceMotion?.attitude.quaternion {
            let attitude = simd_quatd(ix: q.x, iy: q.y, iz: q.z, r: q.w)
            let reference = neutral ?? attitude
            // Drift slowly toward the current hold, so any comfortable grip becomes the centre.
            neutral = simd_slerp(reference, attitude, 0.004)
            let outward = (reference.inverse * attitude).act(SIMD3<Double>(0, 0, 1))
            let x = Float(-outward.x), y = Float(-outward.y)
            return (rest + [x * 0.3, y * 0.3, 0], .tilt)
        }
        let t = Float(now)
        return (rest + [0.075 * sin(t * 0.8), 0.03 * sin(t * 0.53), 0], .sway)
    }
}
