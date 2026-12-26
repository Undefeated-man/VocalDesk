import AVFAudio
import CoreAudio
import Foundation
import Synchronization

/// Bounded single-producer/single-consumer queue. The tap only copies into
/// preallocated slots. Conversion, file I/O and error propagation stay off it.
package final class RecordingSink: @unchecked Sendable {
    let meter = PeakMeter()
    // Cache the raw pointers at setup. The I/O thread never calls AVFAudio.
    private final class Slot {
        let pcm: AVAudioPCMBuffer
        let channels: UnsafePointer<UnsafeMutablePointer<Float>>
        var frames = 0

        init(_ format: AVAudioFormat) throws {
            pcm = try ProjectPCM.makeBuffer(format: format)
            guard let data = pcm.floatChannelData else { throw AudioError.unsupportedFormat }
            channels = data
        }
    }

    private let slots: [Slot]
    private let bufferCount: Int
    private let stride: Int
    private let observe: ((StereoPeak, Int) -> Void)?
    private let head = Atomic<Int>(0)
    private let tail = Atomic<Int>(0)
    private let accepting = Atomic<Bool>(true)
    private let producing = Atomic<Bool>(false)
    private let overrun = Atomic<Bool>(false)
    private let queue = DispatchQueue(label: "VocalDesk.RecordingWriter", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private let writer: PCMFileWriter
    private let timing: PlaybackTiming?
    private let sampleRate: Double
    private var failure: Error? // Accessed only on queue.

    package var failed: Bool {
        overrun.load(ordering: .relaxed) || !accepting.load(ordering: .acquiring)
    }

    package convenience init(format: AVAudioFormat, url: URL, observe: @escaping (StereoPeak, Int) -> Void) throws {
        try self.init(format: format, url: url, timing: nil, observe: observe)
    }

    init(format: AVAudioFormat, url: URL, timing: PlaybackTiming? = nil,
         observe: ((StereoPeak, Int) -> Void)? = nil) throws {
        bufferCount = format.isInterleaved ? 1 : Int(format.channelCount)
        stride = format.isInterleaved ? Int(format.channelCount) : 1
        self.observe = observe
        self.timing = timing
        sampleRate = format.sampleRate
        slots = try (0..<32).map { _ in try Slot(format) }
        writer = try PCMFileWriter(inputFormat: format, url: url)
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.drain() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(10))
        timer.resume()
    }

    package func receive(_ input: UnsafePointer<AudioBufferList>, frames: Int,
                         hostTime: UInt64? = nil, firstBuffer: Int = 0) {
        if producing.exchange(true, ordering: .sequentiallyConsistent) {
            overrun.store(true, ordering: .relaxed)
            return
        }
        defer { producing.store(false, ordering: .sequentiallyConsistent) }
        guard accepting.load(ordering: .sequentiallyConsistent) else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var copied = timing?.inputPrefix(hostTime: hostTime, frames: frames, sampleRate: sampleRate) ?? 0
        while copied < frames {
            let index = head.load(ordering: .relaxed)
            let slot = slots[index % slots.count]
            guard index - tail.load(ordering: .acquiring) < slots.count,
                  firstBuffer >= 0, buffers.count - firstBuffer == bufferCount else {
                overrun.store(true, ordering: .relaxed)
                return
            }
            let count = min(Int(ProjectPCM.blockSize), frames - copied)
            for channel in 0..<bufferCount {
                let source = buffers[firstBuffer + channel]
                guard let data = source.mData, source.mNumberChannels == stride,
                      source.mDataByteSize >= frames * stride * MemoryLayout<Float>.stride else {
                    overrun.store(true, ordering: .relaxed)
                    return
                }
                slot.channels[channel].update(from: data.assumingMemoryBound(to: Float.self) + copied * stride,
                                              count: count * stride)
            }
            slot.frames = count
            head.store(index + 1, ordering: .releasing)
            copied += count
        }
    }

    private func drain() {
        guard failure == nil else { return }
        var index = tail.load(ordering: .relaxed)
        let end = head.load(ordering: .acquiring)
        do {
            while index < end {
                let slot = slots[index % slots.count]
                slot.pcm.frameLength = AVAudioFrameCount(slot.frames)
                meter.update(slot.pcm.audioBufferList, frames: slot.frames)
                observe?(meter.value, slot.frames)
                try writer.write(slot.pcm)
                index += 1
                tail.store(index, ordering: .releasing)
            }
        } catch {
            failure = error
            accepting.store(false, ordering: .sequentiallyConsistent)
        }
    }

    package func finish() throws {
        accepting.store(false, ordering: .sequentiallyConsistent)
        while producing.load(ordering: .sequentiallyConsistent) { Thread.sleep(forTimeInterval: 0.0001) }
        timer.cancel()
        try queue.sync {
            defer { writer.close() }
            drain()
            if let failure { throw failure }
            try writer.write(nil)
            if overrun.load(ordering: .relaxed) { throw AudioError.captureOverrun }
        }
    }
}
