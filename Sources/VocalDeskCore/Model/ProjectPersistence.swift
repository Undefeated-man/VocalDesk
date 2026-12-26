import AVFAudio
import Foundation

public struct LoadedProject: Sendable {
    public enum Warning: Equatable, Sendable {
        case missingAudio(assetID: UUID, cachedFileName: String)
        case unreadableAudio(assetID: UUID, cachedFileName: String)
    }

    public let project: Project
    public let sources: [UUID: StereoBuffer]
    public let waveforms: [UUID: WaveformPyramid]
    public let warnings: [Warning]
}

public struct ProjectPersistence: Sendable {
    public enum Failure: Error, Equatable {
        case unsupportedVersion(Int)
        case invalidPackage
        case invalidAsset(UUID)
        case missingSource(UUID)
    }

    private struct Manifest: Codable {
        static let currentVersion = 1
        let version: Int
        let project: Project

        init(project: Project) {
            version = Self.currentVersion
            self.project = project
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            version = try fields.decode(Int.self, forKey: .version)
            guard version == Self.currentVersion else { throw Failure.unsupportedVersion(version) }
            project = try fields.decode(Project.self, forKey: .project)
        }
    }

    public init() {}

    /// Supply buffers for new assets and Save As. Existing CAFs in Audio/ can
    /// be reused on metadata-only saves. The manifest is published last.
    @discardableResult
    public func save(_ project: Project, sources: [UUID: StereoBuffer] = [:], to package: URL) throws -> Project {
        let audio = try audioDirectory(in: package)
        var saved = project
        // P0 bounces are WAV. Keep the ID (and all clip references) when packaging them.
        for i in saved.assets.indices where saved.assets[i].cachedFileName.lowercased().hasSuffix(".wav") {
            saved.assets[i].cachedFileName = saved.assets[i].id.uuidString + ".caf"
        }
        try validate(saved, in: audio)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Manifest(project: saved))
        let manager = FileManager.default
        try manager.createDirectory(at: audio, withIntermediateDirectories: true)
        let staging = package.appendingPathComponent(".save-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        // Finish all conversions and validation before replacing any existing file.
        var pending: [(temporary: URL, destination: URL)] = []
        for (original, asset) in zip(project.assets, saved.assets) {
            let url = audio.appendingPathComponent(asset.cachedFileName)
            var buffer = sources[asset.id]
            if buffer == nil, original.cachedFileName != asset.cachedFileName {
                let wav = try cacheURL(for: original, in: audio)
                buffer = try AudioImporter().readCache(at: wav)
            }
            if let buffer {
                guard buffer.frameCount == asset.frameCount else { throw Failure.invalidAsset(asset.id) }
                let temp = staging.appendingPathComponent(asset.cachedFileName)
                try writeCAF(buffer, to: temp)
                pending.append((temp, url))
            } else {
                guard manager.fileExists(atPath: url.path) else { throw Failure.missingSource(asset.id) }
                _ = try openCache(at: url, asset: asset)
            }
        }
        let manifest = staging.appendingPathComponent("project.json")
        try data.write(to: manifest)
        pending.append((manifest, package.appendingPathComponent("project.json")))
        for (temp, destination) in pending {
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: temp)
            } else {
                try manager.moveItem(at: temp, to: destination)
            }
        }
        return saved
    }

    public func load(from package: URL) throws -> LoadedProject {
        let audio = try audioDirectory(in: package)
        let data = try Data(contentsOf: package.appendingPathComponent("project.json"))
        let project = try JSONDecoder().decode(Manifest.self, from: data).project
        try validate(project, in: audio)
        var sources: [UUID: StereoBuffer] = [:]
        var waveforms: [UUID: WaveformPyramid] = [:]
        var warnings: [LoadedProject.Warning] = []
        for asset in project.assets {
            let url = audio.appendingPathComponent(asset.cachedFileName)
            guard FileManager.default.fileExists(atPath: url.path) else {
                warnings.append(.missingAudio(assetID: asset.id, cachedFileName: asset.cachedFileName))
                continue
            }
            do {
                let file = try openCache(at: url, asset: asset)
                let buffer = try AudioImporter().readCache(file)
                guard buffer.frameCount == asset.frameCount else { throw Failure.invalidAsset(asset.id) }
                sources[asset.id] = buffer
                waveforms[asset.id] = WaveformPyramid(buffer: buffer)
            } catch {
                warnings.append(.unreadableAudio(assetID: asset.id, cachedFileName: asset.cachedFileName))
            }
        }
        return LoadedProject(project: project, sources: sources, waveforms: waveforms, warnings: warnings)
    }

    private func audioDirectory(in package: URL) throws -> URL {
        let audio = package.appendingPathComponent("Audio", isDirectory: true)
        guard package.isFileURL, package.pathExtension.lowercased() == "vocaldesk",
              !isLink(audio), !isLink(package.appendingPathComponent("project.json")) else {
            throw Failure.invalidPackage
        }
        return audio
    }

    private func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    private func cacheURL(for asset: AudioSourceAsset, in directory: URL) throws -> URL {
        let name = asset.cachedFileName
        guard !name.contains("/"), !name.contains("\0"), !name.isEmpty, name != ".", name != ".." else {
            throw Failure.invalidAsset(asset.id)
        }
        let url = directory.appendingPathComponent(name)
        guard !isLink(url) else { throw Failure.invalidAsset(asset.id) }
        return url
    }

    private func validate(_ project: Project, in audio: URL) throws {
        var ids = Set<UUID>()
        var names = Set<String>()
        for asset in project.assets {
            let url = try cacheURL(for: asset, in: audio)
            guard ids.insert(asset.id).inserted, names.insert(asset.cachedFileName.lowercased()).inserted,
                  url.pathExtension.lowercased() == "caf", asset.sampleRate == Project.renderSampleRate,
                  asset.channelCount == 2, asset.frameCount > 0 else { throw Failure.invalidAsset(asset.id) }
        }
    }

    private func openCache(at url: URL, asset: AudioSourceAsset) throws -> AVAudioFile {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.fileFormat.commonFormat == .pcmFormatFloat32, file.fileFormat.channelCount == 2,
              file.fileFormat.sampleRate == Project.renderSampleRate, file.length == asset.frameCount else {
            throw Failure.invalidAsset(asset.id)
        }
        return file
    }

    private func writeCAF(_ buffer: StereoBuffer, to url: URL) throws {
        let file = try ProjectPCM.createFile(at: url)
        defer { file.close() }
        let block = try ProjectPCM.makeBuffer()
        let channels = block.floatChannelData!
        try buffer.left.withUnsafeBufferPointer { left in
            try buffer.right.withUnsafeBufferPointer { right in
                var position = 0
                while position < buffer.frameCount {
                    let count = min(Int(block.frameCapacity), buffer.frameCount - position)
                    block.frameLength = AVAudioFrameCount(count)
                    channels[0].update(from: left.baseAddress! + position, count: count)
                    channels[1].update(from: right.baseAddress! + position, count: count)
                    try file.write(from: block)
                    position += count
                }
            }
        }
    }
}
