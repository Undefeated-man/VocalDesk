import SwiftUI
import VocalDeskCore

struct TimeScale {
    let pointsPerSecond: Double
    var offset: Double = 0
    var framesPerPoint: Double { Project.renderSampleRate / pointsPerSecond }

    func x(_ frame: Int64) -> Double { Double(frame) / framesPerPoint - offset }
    func frame(_ x: Double) -> Int64 { Int64(((x + offset) * framesPerPoint).rounded()) }
}

/// All paths are clipped to the visible viewport. A long song never allocates
/// an hours-wide Canvas, even at the highest magnification.
struct TimelinePainter {
    let time: TimeScale
    let grid: BeatGrid
    let pixel: CGFloat

    func ruler(_ context: inout GraphicsContext, size: CGSize) {
        let step = [1, 2, 5, 10, 15, 30, 60].first { Double($0) * time.pointsPerSecond > 64 } ?? 60
        let seconds = Double(step) * time.pointsPerSecond
        let first = max(0, Int(floor(time.offset / seconds)))
        let last = max(first, Int(ceil((time.offset + size.width) / seconds)))
        for i in first...last {
            let x = Double(i) * seconds - time.offset
            let label = Studio.timecode(Int64(i * step) * 48_000, fractional: false)
            text(label, x: x + 6, y: 15, color: Studio.ink, in: &context)
            context.fill(Path(CGRect(x: x, y: 0, width: pixel, height: 21)), with: .color(Studio.edge))
        }
        ticks(&context, size: size, ruler: true)
    }

    func ticks(_ context: inout GraphicsContext, size: CGSize, ruler: Bool) {
        let beat = grid.framesPerBeat / time.framesPerPoint
        let bar = beat * Double(grid.beatsPerBar)
        let interval = beat >= 10 ? 1 : grid.beatsPerBar * max(1, Int(ceil(10 / bar)))
        let width = beat * Double(interval)
        let stride = max(1, Int(ceil(46 / bar)))
        let first = max(0, Int(floor(time.offset / width)))
        let last = max(first, Int(ceil((time.offset + size.width) / width)))
        var strong = Path()
        var weak = Path()
        for i in first...last {
            let index = i * interval
            let x = Double(i) * width - time.offset
            let measure = index.isMultiple(of: grid.beatsPerBar)
            let height = ruler ? (measure ? 14.0 : 6.0) : size.height
            let tick = CGRect(x: x, y: size.height - height, width: pixel, height: height)
            if measure { strong.addRect(tick) } else { weak.addRect(tick) }
            if ruler, measure, (index / grid.beatsPerBar).isMultiple(of: stride) {
                text("\(index / grid.beatsPerBar + 1)", x: x + 6, y: size.height - 13,
                     color: Studio.secondary, in: &context)
            }
        }
        context.fill(weak, with: .color(ruler ? Studio.secondary.opacity(0.6) : Studio.ink.opacity(0.055)))
        context.fill(strong, with: .color(ruler ? Studio.secondary : Studio.edge))
    }

    func text(_ label: String, x: Double, y: Double, color: Color, in context: inout GraphicsContext) {
        let text = Text(verbatim: label).font(Studio.body).monospacedDigit().foregroundStyle(color)
        context.draw(text, at: CGPoint(x: x, y: y), anchor: .leading)
    }

    func lane(_ track: Track, y: Double, width: Double, waves: [UUID: WaveformPyramid],
              selected: UUID?, focused: Bool, in context: inout GraphicsContext) {
        let row = CGRect(x: 0, y: y, width: width, height: Studio.rowHeight)
        if focused { context.fill(Path(row), with: .color(Studio.blue.opacity(0.035))) }
        let bottom = CGRect(x: 0, y: row.maxY - pixel, width: width, height: pixel)
        context.fill(Path(bottom), with: .color(Studio.edge))
        let offset = track.latencyOffsetFrames
        let visible = track.clips.filter {
            time.x($0.endFrame + offset) >= 0 && time.x($0.timelineStartFrame + offset) <= width
        }.sorted { $0.timelineStartFrame < $1.timelineStartFrame }
        let color = Studio.wave(track.role)
        let inner = row.insetBy(dx: 0, dy: 10)
        var selection: CGRect?
        for (i, clip) in visible.enumerated() {
            let start = time.x(clip.timelineStartFrame + offset)
            let rect = CGRect(x: start, y: inner.minY,
                              width: max(1, Double(clip.lengthFrames) / time.framesPerPoint), height: inner.height)
            let box = rect.intersection(inner)
            guard !box.isNull else { continue }
            let active = clip.id == selected
            if active { selection = rect }
            context.fill(Path(box), with: .color(color.opacity(active ? 0.20 : 0.115)))
            context.fill(Path(CGRect(x: box.minX, y: box.minY, width: box.width, height: 2)), with: .color(color))
            var layer = context
            layer.clip(to: Path(box))
            let pyramid = waves[clip.sourceID]
            if let pyramid {
                waveform(pyramid, clip: clip, start: start, box: box, color: color, in: &layer)
            }
            let nextX = i + 1 < visible.count ? time.x(visible[i + 1].timelineStartFrame + offset) : width
            let labelWidth = min(nextX, box.maxX) - box.minX
            if labelWidth > 30 {
                layer.clip(to: Path(CGRect(x: box.minX, y: box.minY, width: labelWidth, height: 30)))
                text(pyramid == nil ? "音频缺失" : clip.name, x: box.minX + 10, y: box.minY + 16,
                     color: Studio.ink, in: &layer)
            }
        }
        // Match the renderer: an arriving take fades against the full active
        // submix, and a fully nested take hands back to that mix at its end.
        var furthest = Int64.min
        for clip in visible {
            if clip.timelineStartFrame < furthest {
                let x = time.x(clip.timelineStartFrame + offset)
                let end = time.x(min(clip.endFrame, furthest) + offset)
                let audio = CGRect(x: inner.minX, y: inner.minY + 29, width: inner.width, height: inner.height - 29)
                overlap(from: x, to: end, contained: clip.endFrame < furthest, bounds: audio, in: &context)
            }
            furthest = max(furthest, clip.endFrame)
        }
        if let selection {
            context.stroke(Path(selection), with: .color(Studio.blue), lineWidth: 1.5)
            for x in [selection.minX + 3, selection.maxX - 5] {
                let handle = CGRect(x: x, y: selection.midY - 14, width: 2, height: 28)
                context.fill(Path(handle), with: .color(Studio.blue))
            }
        }
    }

    private func waveform(_ pyramid: WaveformPyramid, clip: Clip, start: Double, box: CGRect,
                          color: Color, in context: inout GraphicsContext) {
        let level = pyramid.level(framesPerPixel: time.framesPerPoint * pixel)
        let bucket = Int64(level.framesPerBucket)
        let mid = box.midY + 10
        let amplitude = (box.height - 40) / 2
        let end = clip.srcStartFrame + clip.lengthFrames
        var lines = Path()
        var x = box.minX
        while x < box.maxX {
            let from = clip.srcStartFrame + Int64(max(0, (x - start) * time.framesPerPoint))
            let until = min(end, from + Int64(ceil(time.framesPerPoint * pixel)))
            let first = Int(from / bucket)
            let last = min(level.peaks.count, Int((until + bucket - 1) / bucket))
            if first < last {
                var low = Float.zero
                var high = Float.zero
                for i in first..<last {
                    low = min(low, level.peaks[i].min)
                    high = max(high, level.peaks[i].max)
                }
                let top = mid - max(pixel / 2, Double(min(1, high)) * amplitude)
                let bottom = mid + max(pixel / 2, Double(min(1, -low)) * amplitude)
                lines.move(to: CGPoint(x: x, y: top))
                lines.addLine(to: CGPoint(x: x, y: bottom))
            }
            x += pixel
        }
        context.stroke(lines, with: .color(color), lineWidth: pixel)
    }

    private func overlap(from start: Double, to end: Double, contained: Bool,
                         bounds: CGRect, in context: inout GraphicsContext) {
        let left = max(bounds.minX, start)
        let right = min(bounds.maxX, end)
        guard right > left else { return }
        let area = CGRect(x: left, y: bounds.minY, width: right - left, height: bounds.height)
        context.fill(Path(area), with: .color(Studio.surface.opacity(0.62)))
        context.fill(Path(area), with: .color(Studio.blue.opacity(0.14)))
        var curves = Path()
        let steps = min(256, max(12, Int(right - left)))
        for incoming in [true, false] {
            for i in 0...steps {
                let x = left + (right - left) * Double(i) / Double(steps)
                let t = (x - start) / (end - start)
                let angle = (contained ? 2 * min(t, 1 - t) : t) * .pi / 2
                let value = incoming ? sin(angle) : cos(angle)
                let point = CGPoint(x: x, y: bounds.maxY - 3 - value * (bounds.height - 6))
                if i == 0 { curves.move(to: point) } else { curves.addLine(to: point) }
            }
        }
        context.stroke(curves, with: .color(Studio.blue), lineWidth: 1.75)
    }
}
