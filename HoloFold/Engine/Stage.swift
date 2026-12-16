import CoreGraphics
import simd

// All geometry is in metres and is attached to the device, never to the room.
// The viewer looks along -z; +x is right and +y is up as the viewer sees it.

/// A flat piece of display, described by three corners as the viewer sees it.
struct Surface: Equatable {
    var lowerLeft: SIMD3<Float>
    var lowerRight: SIMD3<Float>
    var upperLeft: SIMD3<Float>

    var right: SIMD3<Float> { simd_normalize(lowerRight - lowerLeft) }
    var up: SIMD3<Float> { simd_normalize(upperLeft - lowerLeft) }
    /// Points out of the glass, toward the viewer.
    var normal: SIMD3<Float> { simd_normalize(simd_cross(right, up)) }

    /// A point on the glass; `u` runs left to right, `v` top to bottom, both 0...1.
    func point(u: Float, v: Float) -> SIMD3<Float> {
        upperLeft + (lowerRight - lowerLeft) * u - (upperLeft - lowerLeft) * v
    }
}

/// One surface together with the part of the view that shows it.
struct Panel: Equatable {
    var surface: Surface
    /// In points, in the coordinates of the full-screen view.
    var frame: CGRect
}

/// How the display is being held.
enum Pose: Equatable {
    /// One flat window: any iPhone or iPad, the Duo closed, or the Duo fully open.
    case window
    /// Fold running left to right: the lower half is a floor, the upper half a wall.
    case tabletop
    /// Fold running top to bottom: two walls meeting in a corner, like an open book.
    case book
}

struct Stage: Equatable {
    var pose: Pose
    var panels: [Panel]
    /// Full width of the display, and the height (window, book) or wall height (tabletop).
    var width: Float
    var height: Float
    /// Where a comfortable viewer's eyes are. The picture looks undistorted from here.
    var restEye: SIMD3<Float>

    /// - Parameters:
    ///   - size: full view size in points.
    ///   - fold: the fold band in the same coordinates, or nil when the display is flat.
    ///   - hingeDegrees: 180 is flat, 90 is a right angle.
    ///   - metresPerPoint: physical size of a point on this display.
    static func make(size: CGSize, fold: CGRect?, hingeDegrees: Float, metresPerPoint: Float) -> Stage {
        let w = Float(size.width) * metresPerPoint
        let h = Float(size.height) * metresPerPoint
        // Beyond this range one half faces away from the viewer and nothing sensible can be drawn.
        let angle = min(max(hingeDegrees, 50), 175) * .pi / 180

        guard let fold else {
            let surface = Surface(lowerLeft: [-w / 2, -h / 2, 0], lowerRight: [w / 2, -h / 2, 0], upperLeft: [-w / 2, h / 2, 0])
            return Stage(pose: .window,
                         panels: [Panel(surface: surface, frame: CGRect(origin: .zero, size: size))],
                         width: w, height: h, restEye: [0, 0, 0.36])
        }

        if fold.width >= fold.height {
            let y = fold.midY
            let wallHeight = Float(y) * metresPerPoint
            let floorDepth = h - wallHeight
            // The floor lies flat; the wall rises from the fold at the hinge angle.
            let wallUp = SIMD3<Float>(0, sin(angle), cos(angle))
            let left = SIMD3<Float>(-w / 2, 0, 0), right = SIMD3<Float>(w / 2, 0, 0)
            let wall = Surface(lowerLeft: left, lowerRight: right, upperLeft: left + wallUp * wallHeight)
            let floor = Surface(lowerLeft: left + [0, 0, floorDepth], lowerRight: right + [0, 0, floorDepth], upperLeft: left)
            return Stage(pose: .tabletop, panels: [
                Panel(surface: wall, frame: CGRect(x: 0, y: 0, width: size.width, height: y)),
                Panel(surface: floor, frame: CGRect(x: 0, y: y, width: size.width, height: size.height - y)),
            ], width: w, height: wallHeight, restEye: [0, 0.24, 0.32])
        }

        let x = fold.midX
        let leftWidth = Float(x) * metresPerPoint
        let rightWidth = w - leftWidth
        let rightward = SIMD3<Float>(sin(angle / 2), 0, cos(angle / 2))
        let leftward = SIMD3<Float>(-rightward.x, 0, rightward.z)
        let bottom = SIMD3<Float>(0, -h / 2, 0), tall = SIMD3<Float>(0, h, 0)
        let leftPage = Surface(lowerLeft: bottom + leftward * leftWidth, lowerRight: bottom, upperLeft: bottom + leftward * leftWidth + tall)
        let rightPage = Surface(lowerLeft: bottom, lowerRight: bottom + rightward * rightWidth, upperLeft: bottom + tall)
        return Stage(pose: .book, panels: [
            Panel(surface: leftPage, frame: CGRect(x: 0, y: 0, width: x, height: size.height)),
            Panel(surface: rightPage, frame: CGRect(x: x, y: 0, width: size.width - x, height: size.height)),
        ], width: w, height: h, restEye: [0, 0, 0.38])
    }

    /// The panel that holds a point of the view, and where that point is in space.
    func locate(_ point: CGPoint) -> (surface: Surface, position: SIMD3<Float>)? {
        let panel = panels.first { $0.frame.contains(point) } ?? panels.first
        guard let panel, panel.frame.width > 0, panel.frame.height > 0 else { return nil }
        let u = Float((point.x - panel.frame.minX) / panel.frame.width)
        let v = Float((point.y - panel.frame.minY) / panel.frame.height)
        return (panel.surface, panel.surface.point(u: u, v: v))
    }
}

enum OffAxis {
    /// Generalised perspective projection (Kooima, 2008): a skewed frustum whose edges pass
    /// exactly through the corners of a physical screen as seen from `eye`.
    /// Returns world -> clip for Metal (depth 0...1).
    static func matrix(eye: SIMD3<Float>, surface s: Surface, near: Float = 0.01, far: Float = 5) -> simd_float4x4 {
        let vr = s.right, vu = s.up, vn = s.normal
        let a = s.lowerLeft - eye, b = s.lowerRight - eye, c = s.upperLeft - eye
        // An eye on or behind the glass would turn the picture inside out.
        let d = max(-simd_dot(a, vn), 0.02)
        let l = simd_dot(vr, a) * near / d, r = simd_dot(vr, b) * near / d
        let bottom = simd_dot(vu, a) * near / d, top = simd_dot(vu, c) * near / d

        let projection = simd_float4x4(columns: (
            [2 * near / (r - l), 0, 0, 0],
            [0, 2 * near / (top - bottom), 0, 0],
            [(r + l) / (r - l), (top + bottom) / (top - bottom), -far / (far - near), -1],
            [0, 0, -far * near / (far - near), 0]
        ))
        let view = simd_float4x4(columns: (
            [vr.x, vu.x, vn.x, 0],
            [vr.y, vu.y, vn.y, 0],
            [vr.z, vu.z, vn.z, 0],
            [-simd_dot(vr, eye), -simd_dot(vu, eye), -simd_dot(vn, eye), 1]
        ))
        return projection * view
    }
}

/// Where the main subject is inside its picture.
struct Subject: Equatable {
    /// Edges as fractions of the picture, from the top left.
    var left: Float = 0, right: Float = 1, top: Float = 0, bottom: Float = 1
    /// Its average nearness, 0...1.
    var nearness: Float = 0.5
}

/// Where the picture stands on a stage, and how far it reaches in depth.
struct Placement: Equatable {
    var size: SIMD2<Float>
    var bottomCentre: SIMD3<Float>
    var back: Float
    var front: Float

    /// - Parameters:
    ///   - aspect: picture width / height.
    ///   - depth: 0...1, how much relief the user asked for.
    ///   - subject: given when only the subject is shown; it is then sized and stood up by its own outline.
    static func make(stage: Stage, aspect: Float, depth: Float, subject: Subject?) -> Placement {
        if let subject { return alone(stage, aspect, depth, subject) }
        switch stage.pose {
        case .window:
            // The picture fills the glass, with spare margin to look around.
            let width = max(stage.width, stage.height * aspect) * 1.08
            return Placement(size: [width, width / aspect], bottomCentre: [0, -width / aspect / 2, 0], back: -0.075 * depth, front: 0.012 * depth)
        case .tabletop:
            let height = min(stage.height * 1.06, stage.width * 0.98 / aspect)
            return Placement(size: [height * aspect, height], bottomCentre: [0, 0.002, 0.014], back: -0.05 * depth, front: 0.014 + 0.026 * depth)
        case .book:
            let height = min(stage.height * 0.92, stage.width * 0.74 / aspect)
            return Placement(size: [height * aspect, height], bottomCentre: [0, -height / 2, 0.022], back: -0.05 * depth, front: 0.022 + 0.03 * depth)
        }
    }

    private static func alone(_ stage: Stage, _ aspect: Float, _ depth: Float, _ s: Subject) -> Placement {
        let room: SIMD2<Float>, z: Float, relief: Float
        switch stage.pose {
        case .window: room = [stage.width * 0.84, stage.height * 0.72]; z = 0.004; relief = 0.09
        case .tabletop: room = [stage.width * 0.8, stage.height * 0.92]; z = 0.03; relief = 0.075
        case .book: room = [stage.width * 0.6, stage.height * 0.8]; z = 0.03; relief = 0.075
        }
        let w = max(s.right - s.left, 0.05), h = max(s.bottom - s.top, 0.05)
        // A tiny detail in a big photo would turn to mush if it were blown up without limit.
        let height = min(room.y / h, room.x / (w * aspect), room.y * 3)
        let size = SIMD2(height * aspect, height)
        let x = (0.5 - (s.left + s.right) / 2) * size.x
        let feet = stage.pose == .tabletop ? 0.001 : -h * height / 2
        return Placement(size: size, bottomCentre: [x, feet - (1 - s.bottom) * height, z],
                         back: z - relief * depth * s.nearness, front: z + relief * depth * (1 - s.nearness))
    }
}
