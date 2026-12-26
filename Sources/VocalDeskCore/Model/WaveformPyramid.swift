/// Immutable planar Float32 PCM in project frames. Array storage is shared by snapshots.
public struct StereoBuffer: Equatable, Sendable {
    public let left: [Float]
    public let right: [Float]
    public var frameCount: Int { left.count }

    public init(left: [Float], right: [Float]) {
        precondition(left.count == right.count, "Channel lengths must match")
        self.left = left
        self.right = right
    }

    public init(mono: [Float]) { self.init(left: mono, right: mono) }
}

public struct WaveformPyramid: Equatable, Sendable {
    public struct Peak: Equatable, Sendable {
        public let min: Float
        public let max: Float
    }

    public struct Level: Equatable, Sendable {
        public let framesPerBucket: Int
        public let peaks: [Peak]
    }

    public let levels: [Level]

    /// Combine channel extrema, not channel averages, so anti-phase peaks remain visible.
    public init(buffer: StereoBuffer) {
        var base: [Peak] = []
        base.reserveCapacity((buffer.frameCount + 63) / 64)
        for start in stride(from: 0, to: buffer.frameCount, by: 64) {
            var low = Float.infinity
            var high = -Float.infinity
            for i in start..<min(start + 64, buffer.frameCount) {
                low = min(low, buffer.left[i], buffer.right[i])
                high = max(high, buffer.left[i], buffer.right[i])
            }
            base.append(Peak(min: low, max: high))
        }

        var layers = [Level(framesPerBucket: 64, peaks: base)]
        for size in [512, 4096] {
            let previous = layers[layers.count - 1].peaks
            var peaks: [Peak] = []
            peaks.reserveCapacity((previous.count + 7) / 8)
            for start in stride(from: 0, to: previous.count, by: 8) {
                var low = previous[start].min
                var high = previous[start].max
                for i in (start + 1)..<min(start + 8, previous.count) {
                    low = min(low, previous[i].min)
                    high = max(high, previous[i].max)
                }
                peaks.append(Peak(min: low, max: high))
            }
            layers.append(Level(framesPerBucket: size, peaks: peaks))
        }
        levels = layers
    }

    public func level(framesPerPixel: Double) -> Level {
        levels.last { Double($0.framesPerBucket) <= framesPerPixel } ?? levels[0]
    }
}
