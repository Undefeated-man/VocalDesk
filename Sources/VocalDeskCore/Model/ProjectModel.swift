import Foundation

public struct Project: Codable, Equatable, Sendable {
    public static let renderSampleRate = 48_000.0
    // Even two bars at 40 BPM must fit the signed timeline.
    private static let maxNumerator = Int.max / Int(2 * renderSampleRate * 60 / 40)
    public let sampleRate: Double
    public var bpm: Double {
        didSet { bpm = min(240, max(40, bpm)) }
    }
    public var timeSignatureNumerator: Int {
        didSet { timeSignatureNumerator = min(Self.maxNumerator, max(1, timeSignatureNumerator)) }
    }
    public var isMetronomeEnabled: Bool
    public var metronomeVolume: Float {
        didSet { metronomeVolume = min(1, max(0, metronomeVolume)) }
    }
    public var countInBars: Int {
        didSet { countInBars = min(2, max(0, countInBars)) }
    }
    public var tracks: [Track]
    public var assets: [AudioSourceAsset]

    public init(
        bpm: Double = 120, timeSignatureNumerator: Int = 4,
        isMetronomeEnabled: Bool = false, metronomeVolume: Float = 0.7, countInBars: Int = 0,
        tracks: [Track] = [], assets: [AudioSourceAsset] = []
    ) {
        self.sampleRate = Self.renderSampleRate
        self.bpm = min(240, max(40, bpm))
        self.timeSignatureNumerator = min(Self.maxNumerator, max(1, timeSignatureNumerator))
        self.isMetronomeEnabled = isMetronomeEnabled
        self.metronomeVolume = min(1, max(0, metronomeVolume))
        self.countInBars = min(2, max(0, countInBars))
        self.tracks = tracks
        self.assets = assets
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard try values.decode(Double.self, forKey: .sampleRate) == Self.renderSampleRate else {
            throw AudioError.unsupportedFormat
        }
        try self.init(
            bpm: values.decode(Double.self, forKey: .bpm),
            timeSignatureNumerator: values.decodeIfPresent(Int.self, forKey: .timeSignatureNumerator) ?? 4,
            isMetronomeEnabled: values.decodeIfPresent(Bool.self, forKey: .isMetronomeEnabled) ?? false,
            metronomeVolume: values.decodeIfPresent(Float.self, forKey: .metronomeVolume) ?? 0.7,
            countInBars: values.decodeIfPresent(Int.self, forKey: .countInBars) ?? 0,
            tracks: values.decode([Track].self, forKey: .tracks),
            assets: values.decode([AudioSourceAsset].self, forKey: .assets))
    }

    public static func makeDefaultVocalStudio() -> Project {
        Project(tracks: [
            Track(name: "伴奏", role: .backing),
            Track(name: "人声 1", role: .vocal, isArmed: true),
        ])
    }
}

public struct Track: Identifiable, Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case backing, vocal }

    public let id: UUID
    public var name: String
    public var role: Role
    public var clips: [Clip]
    public var volume: Float {
        didSet { volume = min(1.5, max(0, volume)) }
    }
    /// Stereo balance. Center preserves unity on both channels.
    public var pan: Float {
        didSet { pan = min(1, max(-1, pan)) }
    }
    public var isMuted: Bool
    public var isSolo: Bool
    public var latencyOffsetMs: Double
    public var isArmed: Bool
    public var fxState: VocalFXState

    public init(
        id: UUID = UUID(), name: String, role: Role = .vocal, clips: [Clip] = [],
        volume: Float = 1, pan: Float = 0, isMuted: Bool = false, isSolo: Bool = false,
        latencyOffsetMs: Double = 0, isArmed: Bool = false, fxState: VocalFXState = .init()
    ) {
        self.id = id
        self.name = name
        self.role = role
        self.clips = clips
        self.volume = min(1.5, max(0, volume))
        self.pan = min(1, max(-1, pan))
        self.isMuted = isMuted
        self.isSolo = isSolo
        self.latencyOffsetMs = latencyOffsetMs
        self.isArmed = isArmed
        self.fxState = fxState
    }

    /// The sole rounding step when moving from milliseconds to project frames.
    public var latencyOffsetFrames: Int64 {
        Int64(exactly: (latencyOffsetMs * (Project.renderSampleRate / 1_000)).rounded()) ?? 0
    }
}

public struct Clip: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var sourceID: UUID
    public var name: String
    public var srcStartFrame: Int64
    public var lengthFrames: Int64
    public var timelineStartFrame: Int64
    public var fadeInFrames: Int64
    public var fadeOutFrames: Int64
    public var gain: Float

    public init(
        id: UUID = UUID(), sourceID: UUID, name: String = "", srcStartFrame: Int64 = 0,
        lengthFrames: Int64, timelineStartFrame: Int64 = 0, fadeInFrames: Int64 = 0,
        fadeOutFrames: Int64 = 0, gain: Float = 1
    ) {
        self.id = id
        self.sourceID = sourceID
        self.name = name
        self.srcStartFrame = srcStartFrame
        self.lengthFrames = lengthFrames
        self.timelineStartFrame = timelineStartFrame
        self.fadeInFrames = fadeInFrames
        self.fadeOutFrames = fadeOutFrames
        self.gain = gain
    }
}

public struct AudioSourceAsset: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var originalName: String
    public var cachedFileName: String
    public var sampleRate: Double
    public var channelCount: Int
    public var frameCount: Int64

    public init(
        id: UUID = UUID(), originalName: String, cachedFileName: String,
        sampleRate: Double = Project.renderSampleRate, channelCount: Int = 2, frameCount: Int64
    ) {
        self.id = id
        self.originalName = originalName
        self.cachedFileName = cachedFileName
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.frameCount = frameCount
    }
}

public struct VocalFXState: Codable, Equatable, Sendable {
    public struct EQBand: Codable, Equatable, Sendable {
        public var frequencyHz: Float
        public var gainDB: Float
        public var q: Float

        public init(frequencyHz: Float, gainDB: Float, q: Float = 1) {
            self.frequencyHz = frequencyHz
            self.gainDB = gainDB
            self.q = q
        }
    }

    public struct Compressor: Codable, Equatable, Sendable {
        public var isEnabled = false
        public var thresholdDB: Float = -18
        public var ratio: Float = 3
        public var attackMs: Float = 10
        public var releaseMs: Float = 100
        public init() {}
    }

    public struct Gate: Codable, Equatable, Sendable {
        public var isEnabled = false
        public var thresholdDB: Float = -50
        public var releaseMs: Float = 120
        public init() {}
    }

    public struct Reverb: Codable, Equatable, Sendable {
        /// 0 is dry. 1 is fully wet.
        public var mix: Float
        public init(mix: Float = 0) { self.mix = mix }
    }

    public var eqBands: [EQBand]
    public var compressor: Compressor
    public var gate: Gate
    public var reverb: Reverb
    public var presetName: String

    public init(
        eqBands: [EQBand] = [], compressor: Compressor = .init(), gate: Gate = .init(),
        reverb: Reverb = .init(), presetName: String = "Dry"
    ) {
        self.eqBands = eqBands
        self.compressor = compressor
        self.gate = gate
        self.reverb = reverb
        self.presetName = presetName
    }
}
