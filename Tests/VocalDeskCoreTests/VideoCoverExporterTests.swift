import AVFoundation
import CoreText
import Foundation
import Synchronization
import Testing
@testable import VocalDeskCore

struct VideoCoverExporterTests {
    @Test func allSubtitleFontsResolveAndDrawDistinctGlyphs() throws {
        let defaults = VideoCoverConfig()
        #expect(defaults.fontStyle == .xingkaiBrush && defaults.backgroundStyle == .vinyl)
        #expect(defaults.backgroundVideoURL == nil)
        let families = CTFontManagerCopyAvailableFontFamilyNames() as! [String]
        let expected: [SubtitleFontStyle: [String]] = [
            .xingkaiBrush: ["Xingkai SC", "STXingkai"],
            .xiaolai: ["Xiaolai SC", "Xiaolai Mono SC", "HanziPen SC", "Wawati SC"],
            .songti: ["Songti SC", "STSong"],
            .kaiti: ["Kaiti SC", "STKaiti"]
        ]
        var pictures: [String: Data] = [:]
        for style in SubtitleFontStyle.allCases {
            let name = style.resolvedFontName
            let resolved = CTFontCreateWithName(name as CFString, 90, nil)
            #expect(CTFontCopyPostScriptName(resolved) as String == name && name != "Helvetica")
            if let first = expected[style]?.first(where: families.contains), name != "XiaolaiSC-Regular" {
                #expect(CTFontCopyFamilyName(resolved) as String == first)
            }
            let config = VideoCoverConfig(fontStyle: style, backgroundStyle: .customImage)
            let renderer = try VideoCoverRenderer(preview: config, image: nil)
            let pixels = try raster(renderer.previewFrame(text: "山川入海", time: 0))
            let blank = try raster(renderer.previewFrame(text: "", time: 0))
            let hidden = try raster(renderer.previewFrame(text: "山川入海", time: 0, alpha: 0))
            let fading = try raster(renderer.previewFrame(text: "山川入海", time: 0.125, alpha: 0.5))
            let redraw = try raster(renderer.previewFrame(text: "山川入海", time: 3))
            #expect(hidden == blank && fading != blank && fading != pixels)
            #expect(pixels != blank)
            #expect(pixels == redraw)
            pictures[name] = pixels
        }
        #expect(Set(pictures.values).count == pictures.count)
    }

    @Test func dryBrushThinsOnlyPartOfTheOriginalStrokes() throws {
        let box = CGRect(x: 0, y: 0, width: 640, height: 180)
        func glyphs(textured: Bool) throws -> [UInt8] {
            let mask = try VideoCoverRenderer.bitmap(box.size)
            CoverTypography.draw("风起山海", in: box, size: 128, context: mask,
                                 fontName: SubtitleFontStyle.xingkaiBrush.resolvedFontName)
            if textured { CoverTypography.applyBristles(to: mask) }
            let bytes = try #require(mask.data).assumingMemoryBound(to: UInt8.self)
            return stride(from: 3, to: mask.bytesPerRow * mask.height, by: 4).map { bytes[$0] }
        }
        let plain = try glyphs(textured: false)
        let first = try glyphs(textured: true)
        let repeatDraw = try glyphs(textured: true)
        #expect(first == repeatDraw)
        let changed = zip(plain, first).filter { $0 != $1 }
        #expect(!changed.isEmpty && changed.count < plain.filter { $0 > 0 }.count / 3)
        #expect(changed.allSatisfy { original, brushed in brushed < original && Int(brushed) * 3 + 2 >= Int(original) })
    }

    @Test func animatedScenesMoveWhileTheCaptionHolds() throws {
        for style in [VideoBackgroundStyle.vinyl, .luminousFlow] {
            let config = VideoCoverConfig(title: "晚风", subtitle: "录音室", backgroundStyle: style)
            let renderer = try VideoCoverRenderer(preview: config, image: nil)
            let first = try raster(renderer.previewFrame(text: "长音", time: 0))
            let later = try raster(renderer.previewFrame(text: "长音", time: 4.5))
            let repeated = try raster(renderer.previewFrame(text: "长音", time: 0))
            #expect(first != later)
            #expect(first == repeated)
            if style == .vinyl {
                let cover = try VideoCoverRenderer.preview(config: VideoCoverConfig(backgroundStyle: .customImage),
                                                           image: nil, text: "封面")
                let labeled = try raster(VideoCoverRenderer.preview(config: config, image: cover, text: "长音"))
                #expect(labeled != first)
            }
        }
    }

    private func raster(_ image: CGImage) throws -> Data {
        let provider = try #require(image.dataProvider)
        return try #require(provider.data) as Data
    }

    @Test func timedLyricsUseOffsetNextCueAndRecordingEnd() throws {
        var lyrics = LyricsDocument()
        lyrics.applyRawText("[offset:1250]\n[00:07.50]第二行\n[00:02.00]第一行\n[00:13.00]第三行")
        let screens = SubtitleTimelineBuilder.autoGenerate(lyrics: lyrics, totalDurationSec: 18, fallbackTitle: "")
        #expect(screens.map(\.text) == ["第一行", "第二行", "第三行"])
        #expect(screens.map(\.startSec) == [3.25, 8.75, 14.25])
        #expect(screens.map(\.durationSec) == [5.5, 5.5, 3.75])
        lyrics.timeOffsetSec = -3
        let clipped = SubtitleTimelineBuilder.autoGenerate(lyrics: lyrics, totalDurationSec: 9, fallbackTitle: "")
        #expect(clipped.map(\.startSec) == [0, 4.5, 9])
        #expect(clipped.last?.durationSec == 0.8)
        let data = try JSONEncoder().encode(screens)
        #expect(try JSONDecoder().decode([SubtitleScreen].self, from: data) == screens)
    }

    @Test func weightedLinesFillTheSongAndRespectShortLines() {
        var lyrics = LyricsDocument()
        lyrics.applyRawText("天空\n天空很蓝\none two three")
        let screens = SubtitleTimelineBuilder.autoGenerate(lyrics: lyrics, totalDurationSec: 20, fallbackTitle: "")
        let weights = lyrics.lines.map { LyricsDocument.singableWeight(of: $0.text) }
        for (screen, weight) in zip(screens, weights) {
            #expect(abs(screen.durationSec - 20 * weight / weights.reduce(0, +)) < 1e-9)
        }
        #expect(screens.count == 3)
        #expect(screens.first?.startSec == 0)
        #expect(screens.last?.endSec == 20)
        lyrics.applyRawText("[00:01.00]短\n[00:02.00]一二三四五六七八九十\n[00:03.00]一二三四五")
        lyrics.syncWithTimestamps = false
        let limited = SubtitleTimelineBuilder.autoGenerate(lyrics: lyrics, totalDurationSec: 3.8, fallbackTitle: "")
        #expect(limited.map(\.startSec) == [0, 0.8, 2.8])
        #expect(limited.map(\.durationSec) == [0.8, 2, 1])
        let short = SubtitleTimelineBuilder.autoGenerate(lyrics: lyrics, totalDurationSec: 1.5, fallbackTitle: "")
        #expect(short.map(\.durationSec) == [0.5, 0.5, 0.5])
        let fallback = SubtitleTimelineBuilder.autoGenerate(lyrics: nil, totalDurationSec: 42, fallbackTitle: "独奏")
        #expect(fallback.count == 1 && fallback.first?.text == "独奏" && fallback.first?.endSec == 42)
    }

    @Test func ripplePreservesIntroEditsAndScreenIdentity() {
        var screens = (0..<3).map { SubtitleScreen(text: "\($0)", startSec: 1 + Double($0) * 2, durationSec: 2) }
        let ids = screens.map(\.id)
        SubtitleTimelineBuilder.updateDuration(of: ids[1], to: 4.5, in: &screens)
        #expect(screens.map(\.startSec) == [1, 3, 7.5])
        SubtitleTimelineBuilder.updateDuration(of: ids[0], to: -1, in: &screens)
        #expect(screens.map(\.startSec) == [1, 1.4, 5.9])
        #expect(screens.map(\.durationSec) == [0.4, 4.5, 2])
        screens[1].startSec = 20
        screens[0].durationSec = 2
        SubtitleTimelineBuilder.reflowStartTimes(&screens)
        #expect(screens.map(\.startSec) == [1, 3, 7.5])
        screens[1].text = "新字幕"
        SubtitleTimelineBuilder.fitToAudio(&screens, totalDurationSec: 15)
        #expect(screens.map(\.id) == ids && screens[1].text == "新字幕")
        #expect(screens.first?.startSec == 1 && screens.last?.endSec == 15)
    }

    @Test func fadesAndHeldFramesUseTheSameVisualState() {
        let screens = [SubtitleScreen(text: "一", startSec: 1, durationSec: 2),
                       SubtitleScreen(text: "二", startSec: 3, durationSec: 2)]
        var cursor = SubtitleFrameCursor(screens: screens, endSec: 4)
        #expect(cursor.state(at: 0.5).index == nil)
        #expect(cursor.state(at: 1.125).alpha == 128)
        let held = cursor.state(at: 1.25)
        #expect(held.index == 0 && held.alpha == 255)
        #expect(cursor.state(at: 2.75) == held)
        #expect(cursor.state(at: 2.875).alpha == 128)
        #expect(cursor.state(at: 3).alpha == 0)
        #expect(cursor.state(at: 3.25).index == 1)
        #expect(cursor.state(at: 3.875).alpha == 128)
        #expect(cursor.state(at: 4).index == nil)
    }

    @Test func previewAndEncoderDrawAllAspectRatios() throws {
        var config = VideoCoverConfig(title: "夜航", subtitle: "VocalDesk")
        #expect(config.backdropDimming == 0.42)
        config.backdropDimming = 1
        #expect(config.backdropDimming == 0.75)
        for ratio in VideoAspectRatio.allCases {
            config.aspectRatio = ratio
            let preview = try VideoCoverRenderer.preview(config: config, image: nil, text: "窗外的光")
            #expect(preview.width * 2 == ratio.pixelWidth && preview.height * 2 == ratio.pixelHeight)
            let renderer = try VideoCoverRenderer(config: config)
            let stride = ratio.pixelWidth * 4
            var pixels = Data(count: stride * ratio.pixelHeight)
            try pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                let base = try #require(bytes.baseAddress)
                try renderer.draw(text: "窗外的光", alpha: 0, data: base, bytesPerRow: stride)
            }
            let background = pixels
            try pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                let base = try #require(bytes.baseAddress)
                try renderer.draw(text: "窗外的光", alpha: 1, data: base, bytesPerRow: stride)
            }
            #expect(pixels != background)
            #expect(pixels.prefix(100 * stride) == background.prefix(100 * stride))
        }
    }

    @Test func readerKeepsPCMFormatTimestampsAndFinalPartialBlock() throws {
        try withAudioFolder { directory in
            let wav = directory.appendingPathComponent("mix.wav")
            let file = try ProjectPCM.createFile(at: wav)
            let block = try ProjectPCM.makeBuffer()
            for channel in 0..<2 {
                block.floatChannelData![channel].update(repeating: 0.05, count: Int(block.frameCapacity))
            }
            for length in [4000, 4000, 277] {
                block.frameLength = AVAudioFrameCount(length)
                try file.write(from: block)
            }
            file.close()
            let pcm = try MovieAudio(wav: wav)
            var samples: Int64 = 0
            while let sample = try pcm.nextSample() {
                let time = CMSampleBufferGetPresentationTimeStamp(sample)
                #expect(time == CMTime(value: samples, timescale: 48_000))
                let format = try #require(CMSampleBufferGetFormatDescription(sample))
                let stream = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
                #expect(stream.mFormatID == kAudioFormatLinearPCM && stream.mBitsPerChannel == 32)
                #expect(stream.mSampleRate == 48_000 && stream.mChannelsPerFrame == 2)
                samples += Int64(CMSampleBufferGetNumSamples(sample))
            }
            #expect(samples == 8277)
        }
    }

    @Test func exportCreatesH264AndStereoAACTracks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("test.mp4")
        try Data("old movie".utf8).write(to: url)
        let id = UUID()
        let track = Track(name: "Test", clips: [Clip(sourceID: id, lengthFrames: 48_000)])
        let samples = (0..<48_000).map { Float(sin(Double($0) * 0.05) * 0.1) }
        let plan = snapshot([track], [id: StereoBuffer(mono: samples)])
        let config = VideoCoverConfig(aspectRatio: .square1x1, title: "测试", subtitle: "VocalDesk",
                                      screens: [SubtitleScreen(text: "窗外的光", startSec: 0, durationSec: 1)])
        let reports = Mutex([Double]())
        try VideoCoverExporter().exportVideo(snapshot: plan, config: config, to: url) { fraction, _ in
            reports.withLock { $0.append(fraction) }
        }
        let fractions = reports.withLock { $0 }
        #expect(fractions.first == 0 && fractions.contains(0.2) && fractions.last == 1)
        #expect(fractions == fractions.sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["test.mp4"])
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        try #require(video.count == 1 && audio.count == 1)
        let size = try await video[0].load(.naturalSize)
        let fps = try await video[0].load(.nominalFrameRate)
        let duration = try await asset.load(.duration)
        #expect(size == CGSize(width: 1080, height: 1080))
        #expect(abs(fps - 24) < 0.1 && abs(duration.seconds - 1) < 1.0 / 24)
        let videoFormats = try await video[0].load(.formatDescriptions)
        let audioFormats = try await audio[0].load(.formatDescriptions)
        let codec = try #require(videoFormats.first)
        #expect(CMFormatDescriptionGetMediaSubType(codec) == kCMVideoCodecType_H264)
        let format = try #require(audioFormats.first)
        let stream = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
        #expect(stream.mFormatID == kAudioFormatMPEG4AAC)
        #expect(stream.mSampleRate == 48_000 && stream.mChannelsPerFrame == 2)
    }
}

extension VideoCoverExporterTests {
    @Test func transparentVideoRevealsTheMatteEvenInAReusedBuffer() throws {
        let renderer = try VideoCoverRenderer(config: VideoCoverConfig(aspectRatio: .square1x1,
                                                                       backgroundStyle: .customVideo))
        let context = try VideoCoverRenderer.bitmap(CGSize(width: 32, height: 32))
        context.clear(CGRect(x: 0, y: 0, width: 32, height: 32))
        let image = try #require(context.makeImage())
        let frame = BackgroundVideoReader.Frame(image: image, transform: .identity)
        func composite(over byte: UInt8) throws -> Data {
            var pixels = Data(repeating: byte, count: 1080 * 1080 * 4)
            try pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                let base = try #require(bytes.baseAddress)
                try renderer.draw(text: "", alpha: 0, data: base, bytesPerRow: 1080 * 4, videoFrame: frame)
            }
            return pixels
        }
        let clear = try composite(over: 0)
        let reused = try composite(over: 255)
        #expect(clear == reused)
        #expect(clear[0] > 0 && clear[3] == 255)
    }

    @Test func customVideoLoopsUprightAndExportsOnlyTheProjectMix() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let background = directory.appendingPathComponent("rotated.mov")
        try await makeVideoFixture(at: background)
        let thumbnail = try await VideoCoverRenderer.videoThumbnail(at: background)
        #expect(thumbnail.width == 180 && thumbnail.height == 320)
        #expect(try color(at: 0.25, in: thumbnail) == .red)
        #expect(try color(at: 0.75, in: thumbnail) == .green)
        let original = try await audioSamples(in: AVURLAsset(url: background))
        #expect(amplitude(1800, in: original) > 0.1)

        let vocal = UUID(), backing = UUID()
        let plan = snapshot([
            Track(name: "人声", clips: [Clip(sourceID: vocal, lengthFrames: 60_000)]),
            Track(name: "伴奏", role: .backing, clips: [Clip(sourceID: backing, lengthFrames: 60_000)])
        ], [vocal: StereoBuffer(mono: tone(440, count: 60_000)), backing: StereoBuffer(mono: tone(660, count: 60_000))])
        let url = directory.appendingPathComponent("mix.mp4")
        let held = SubtitleScreen(text: "浪潮", startSec: 0, durationSec: 1.25)
        let config = VideoCoverConfig(aspectRatio: .square1x1, screens: [held],
                                      backgroundStyle: .customVideo, backgroundVideoURL: background)
        let preview = try VideoCoverRenderer(preview: config, image: thumbnail)
        for (time, colorAtTop) in [(0.375, Swatch.blue), (0.125, .red), (0.875, .blue), (1.0, .red)] {
            let frame = try preview.previewFrame(text: "", time: time)
            #expect(try color(at: 0.1, in: frame) == colorAtTop)
        }
        let mix = try VideoCoverExporter.Mix(snapshot: plan)
        try VideoCoverExporter().exportVideo(snapshot: plan, config: config, to: url, preparedMix: mix)
        let movie = AVURLAsset(url: url)
        let length = try await movie.load(.duration)
        #expect(abs(length.seconds - 1.25) < 1.0 / 24)
        let samples = try await audioSamples(in: movie)
        #expect(amplitude(440, in: samples) > 0.05)
        #expect(amplitude(660, in: samples) > 0.05)
        #expect(amplitude(1800, in: samples) < 0.003)
        let frames = AVAssetImageGenerator(asset: movie)
        frames.requestedTimeToleranceBefore = .zero
        frames.requestedTimeToleranceAfter = .zero
        // Six 12 fps source frames loop every 12 output frames. The original
        // soundtrack is deliberately longer, and must not delay the wrap.
        for i in [0, 5, 6, 11, 12, 17, 18, 23, 24, 29] {
            let frame = try await frames.image(at: CMTime(value: Int64(i), timescale: 24)).image
            #expect(frame.width == 1080 && frame.height == 1080)
            let firstHalf = i % 12 < 6
            #expect(try color(at: 0.1, in: frame) == (firstHalf ? .red : .blue))
            #expect(try color(at: 0.9, in: frame) == (firstHalf ? .green : .yellow))
        }

        // The same background outlasts this shorter mix. Stop mid-cycle.
        let short = snapshot([Track(name: "人声", clips: [Clip(sourceID: vocal, lengthFrames: 12_000)])],
                             [vocal: StereoBuffer(mono: tone(440, count: 12_000))])
        let excerpt = directory.appendingPathComponent("excerpt.mp4")
        try VideoCoverExporter().exportVideo(snapshot: short, config: config, to: excerpt, preparedMix: mix)
        let excerptLength = try await AVURLAsset(url: excerpt).load(.duration)
        #expect(abs(excerptLength.seconds - 0.25) < 1.0 / 24)
    }

    private enum Swatch { case red, green, blue, yellow, other }

    private func color(at y: CGFloat, in image: CGImage) throws -> Swatch {
        let point = CGRect(x: 0.5 * CGFloat(image.width), y: y * CGFloat(image.height), width: 1, height: 1)
        let crop = try #require(image.cropping(to: point))
        let context = try VideoCoverRenderer.bitmap(CGSize(width: 1, height: 1))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let rgb = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Compare channel dominance across the YUV conversion and the dimming veil.
        let b = Int(rgb[0]), g = Int(rgb[1]), r = Int(rgb[2])
        guard max(r, g, b) > 85 else { return .other }
        if r > 2 * max(g, b) { return .red }
        if g > 2 * max(r, b) { return .green }
        if b > 2 * max(r, g) { return .blue }
        if min(r, g) > 2 * b { return .yellow }
        return .other
    }

    private func tone(_ frequency: Double, count: Int) -> [Float] {
        (0..<count).map { Float(0.22 * sin(2 * .pi * frequency * Double($0) / 48_000)) }
    }

    private func amplitude(_ frequency: Double, in samples: [Float]) -> Double {
        var real = 0.0, imaginary = 0.0
        for (i, sample) in samples.enumerated() {
            let phase = 2 * .pi * frequency * Double(i) / 48_000
            real += Double(sample) * cos(phase)
            imaginary += Double(sample) * sin(phase)
        }
        return 2 * hypot(real, imaginary) / Double(samples.count)
    }

    private func audioSamples(in asset: AVURLAsset) async throws -> [Float] {
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        try #require(tracks.count == 1)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: tracks[0], outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        try #require(reader.startReading())
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            let count = CMBlockBufferGetDataLength(block)
            var stereo = [Float](repeating: 0, count: count / 4)
            let status = stereo.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!)
            }
            try #require(status == noErr)
            samples += stride(from: 0, to: stereo.count, by: 2).map { stereo[$0] }
        }
        try #require(reader.status == .completed && !samples.isEmpty)
        return samples
    }

    /// Landscape storage, portrait transform, red/green then blue/yellow.
    private func makeVideoFixture(at url: URL) async throws {
        let wav = url.deletingLastPathComponent().appendingPathComponent("unwanted.wav")
        let file = try ProjectPCM.createFile(at: wav)
        let signal = tone(1800, count: 36_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 36_000))
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<2 {
            signal.withUnsafeBufferPointer { buffer.floatChannelData![i].update(from: $0.baseAddress!, count: $0.count) }
        }
        try file.write(from: buffer)
        file.close()
        let audioSource = try MovieAudio(wav: wav)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2
        ])
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
        ])
        video.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 180, ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180
        ])
        writer.add(video)
        writer.add(audio)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        let deadline = ContinuousClock.now + .seconds(10)
        var i = 0
        var audioDone = false
        while i < 6 || !audioDone {
            try #require(writer.status == .writing && ContinuousClock.now < deadline)
            if !audioDone && audio.isReadyForMoreMediaData {
                if let sample = try audioSource.nextSample() {
                    try #require(audio.append(sample))
                } else {
                    audio.markAsFinished()
                    audioDone = true
                }
            }
            guard i < 6 && video.isReadyForMoreMediaData else {
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            var result: CVPixelBuffer?
            try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess)
            let pixels = try #require(result)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = try #require(CVPixelBufferGetBaseAddress(pixels))
            for row in 0..<180 {
                let line = (base + row * CVPixelBufferGetBytesPerRow(pixels)).assumingMemoryBound(to: UInt32.self)
                line.update(repeating: i < 3 ? 0xFFFF0000 : 0xFF0000FF, count: 160)
                (line + 160).update(repeating: i < 3 ? 0xFF00FF00 : 0xFFFFFF00, count: 160)
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            try #require(adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(i), timescale: 12)))
            i += 1
            if i == 6 { video.markAsFinished() }
        }
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }
}
