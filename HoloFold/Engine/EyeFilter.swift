import simd

/// One Euro filter (Casiez et al., 2012): steady while the head is still, quick when it moves.
/// A fixed filter has to choose between a trembling picture and one that lags behind the head.
struct EyeFilter {
    /// Higher = less smoothing while still.
    var minCutoff: Float = 1.4
    /// Higher = follows fast movement more closely. The eye moves in metres, so this is a large number.
    var beta: Float = 14
    /// Seconds to look ahead while the head moves.
    var lead: Float = 0.04
    private var value: SIMD3<Float>?
    private var speed = SIMD3<Float>.zero
    private var lastTime = 0.0

    mutating func reset() { value = nil; speed = .zero }

    mutating func callAsFunction(_ input: SIMD3<Float>, at time: Double) -> SIMD3<Float> {
        guard let previous = value, time > lastTime, time - lastTime < 0.5 else {
            value = input; speed = .zero; lastTime = time
            return input
        }
        let dt = Float(time - lastTime)
        lastTime = time
        speed += (( input - previous) / dt - speed) * Self.blend(cutoff: 1, dt: dt)
        let cutoff = minCutoff + beta * simd_length(speed)
        // Distance is estimated from a few pixels between the pupils, so it is the noisiest axis.
        let k = SIMD3<Float>(Self.blend(cutoff: cutoff, dt: dt), Self.blend(cutoff: cutoff, dt: dt), Self.blend(cutoff: cutoff * 0.45, dt: dt))
        let next = previous + (input - previous) * k
        value = next
        // The camera, the search for the eyes and the display together are some 45 ms behind the head.
        // Aim ahead while it moves; at rest that would only amplify the noise.
        let pace = min(max((simd_length(speed) - 0.03) / 0.12, 0), 1)
        return next + speed * lead * pace
    }

    private static func blend(cutoff: Float, dt: Float) -> Float {
        let tau = 1 / (2 * .pi * cutoff)
        return 1 / (1 + tau / dt)
    }
}

/// Finds out whether the viewer looks with one eye. The two eyes are 6 cm apart, so at arm's length
/// each of them needs a clearly different picture.
struct OpenEye {
    private var side = 0      // -1 only the left is open, 1 only the right, 0 both
    private var waiting = 0   // frames in a row that disagree with `side`
    private var share: Float = 0.5

    /// How far from the left eye (0) to the right eye (1) the viewpoint lies. Glides, so the picture never jumps.
    mutating func callAsFunction(left: Float, right: Float) -> Float {
        let most = max(left, right), least = min(left, right)
        // A blink closes both, and small differences are normal, so only a clear and lasting difference counts.
        let closed = least < most * (side == 0 ? 0.55 : 0.75) && most > 0.05
        let seen = closed ? (left > right ? -1 : 1) : 0
        waiting = seen == side ? 0 : waiting + 1
        if waiting >= 8 { side = seen; waiting = 0 }
        share += ((Float(side) + 1) / 2 - share) * 0.2
        return share
    }
}
