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
    public var lyrics: LyricsDocument?
    public var videoCover: VideoCoverConfig?

    public init(
        bpm: Double = 120, timeSignatureNumerator: Int = 4,
        isMetronomeEnabled: Bool = false, metronomeVolume: Float = 0.7, countInBars: Int = 0,
        tracks: [Track] = [], assets: [AudioSourceAsset] = [], lyrics: LyricsDocument? = nil,
        videoCover: VideoCoverConfig? = nil
    ) {
        self.sampleRate = Self.renderSampleRate
        self.bpm = min(240, max(40, bpm))
        self.timeSignatureNumerator = min(Self.maxNumerator, max(1, timeSignatureNumerator))
        self.isMetronomeEnabled = isMetronomeEnabled
        self.metronomeVolume = min(1, max(0, metronomeVolume))
        self.countInBars = min(2, max(0, countInBars))
        self.tracks = tracks
        self.assets = assets
        self.lyrics = lyrics
        self.videoCover = videoCover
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
            assets: values.decode([AudioSourceAsset].self, forKey: .assets),
            lyrics: values.decodeIfPresent(LyricsDocument.self, forKey: .lyrics),
            videoCover: values.decodeIfPresent(VideoCoverConfig.self, forKey: .videoCover))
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

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: c.decode(UUID.self, forKey: .id), name: c.decode(String.self, forKey: .name),
            role: c.decode(Role.self, forKey: .role), clips: c.decode([Clip].self, forKey: .clips),
            volume: c.decode(Float.self, forKey: .volume), pan: c.decode(Float.self, forKey: .pan),
            isMuted: c.decode(Bool.self, forKey: .isMuted), isSolo: c.decode(Bool.self, forKey: .isSolo),
            latencyOffsetMs: c.decode(Double.self, forKey: .latencyOffsetMs),
            isArmed: c.decode(Bool.self, forKey: .isArmed),
            fxState: c.decodeIfPresent(VocalFXState.self, forKey: .fxState) ?? .init())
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

public enum VocalFXPresetID: String, Codable, Sendable {
    case dry, clear, ktv, studio, bathroom, custom
}

public enum EQFilterType: String, CaseIterable, Codable, Sendable {
    case highPass, lowShelf, parametric, highShelf
}

private extension Float {
    func limited(to range: ClosedRange<Float>) -> Float {
        min(range.upperBound, max(range.lowerBound, self))
    }
}

public struct NoiseGateSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var thresholdDb: Float { didSet { thresholdDb = thresholdDb.limited(to: -70...0) } }
    public var attackMs: Float { didSet { attackMs = attackMs.limited(to: 0.1...100) } }
    public var releaseMs: Float { didSet { releaseMs = releaseMs.limited(to: 5...2_000) } }
    /// Positive attenuation in dB when closed.
    public var reductionDb: Float { didSet { reductionDb = reductionDb.limited(to: 0...90) } }

    public init(isEnabled: Bool = false, thresholdDb: Float = -50, attackMs: Float = 2,
                releaseMs: Float = 120, reductionDb: Float = 36) {
        self.isEnabled = isEnabled
        self.thresholdDb = thresholdDb.limited(to: -70...0)
        self.attackMs = attackMs.limited(to: 0.1...100)
        self.releaseMs = releaseMs.limited(to: 5...2_000)
        self.reductionDb = reductionDb.limited(to: 0...90)
    }

    private enum Legacy: CodingKey { case thresholdDB }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: Legacy.self)
        try self.init(
            isEnabled: c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            thresholdDb: c.decodeIfPresent(Float.self, forKey: .thresholdDb)
                ?? old.decodeIfPresent(Float.self, forKey: .thresholdDB) ?? -50,
            attackMs: c.decodeIfPresent(Float.self, forKey: .attackMs) ?? 2,
            releaseMs: c.decodeIfPresent(Float.self, forKey: .releaseMs) ?? 120,
            reductionDb: c.decodeIfPresent(Float.self, forKey: .reductionDb) ?? 36)
    }
}

public struct EQBandSettings: Codable, Equatable, Sendable {
    public var frequency: Float { didSet { frequency = frequency.limited(to: 20...20_000) } }
    public var gainDb: Float { didSet { gainDb = gainDb.limited(to: -12...12) } }
    public var q: Float { didSet { q = q.limited(to: 0.3...8) } }
    public var isEnabled: Bool
    public var filterType: EQFilterType

    public init(frequency: Float, gainDb: Float = 0, q: Float = 1, isEnabled: Bool = true,
                filterType: EQFilterType = .parametric) {
        self.frequency = frequency.limited(to: 20...20_000)
        self.gainDb = gainDb.limited(to: -12...12)
        self.q = q.limited(to: 0.3...8)
        self.isEnabled = isEnabled
        self.filterType = filterType
    }

    private enum Legacy: CodingKey { case frequencyHz, gainDB }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: Legacy.self)
        try self.init(
            frequency: c.decodeIfPresent(Float.self, forKey: .frequency)
                ?? old.decodeIfPresent(Float.self, forKey: .frequencyHz) ?? 1_000,
            gainDb: c.decodeIfPresent(Float.self, forKey: .gainDb)
                ?? old.decodeIfPresent(Float.self, forKey: .gainDB) ?? 0,
            q: c.decodeIfPresent(Float.self, forKey: .q) ?? 1,
            isEnabled: c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            filterType: c.decodeIfPresent(EQFilterType.self, forKey: .filterType) ?? .parametric)
    }
}

public struct CompressorSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var thresholdDb: Float { didSet { thresholdDb = thresholdDb.limited(to: -40...0) } }
    public var headRoomDb: Float { didSet { headRoomDb = headRoomDb.limited(to: 0.1...40) } }
    public var attackSec: Float { didSet { attackSec = attackSec.limited(to: 0.0001...0.2) } }
    public var releaseSec: Float { didSet { releaseSec = releaseSec.limited(to: 0.01...3) } }
    public var makeupGainDb: Float { didSet { makeupGainDb = makeupGainDb.limited(to: -6...18) } }

    public init(isEnabled: Bool = false, thresholdDb: Float = -18, headRoomDb: Float = 6,
                attackSec: Float = 0.01, releaseSec: Float = 0.1, makeupGainDb: Float = 0) {
        self.isEnabled = isEnabled
        self.thresholdDb = thresholdDb.limited(to: -40...0)
        self.headRoomDb = headRoomDb.limited(to: 0.1...40)
        self.attackSec = attackSec.limited(to: 0.0001...0.2)
        self.releaseSec = releaseSec.limited(to: 0.01...3)
        self.makeupGainDb = makeupGainDb.limited(to: -6...18)
    }

    private enum Legacy: CodingKey { case thresholdDB, ratio, attackMs, releaseMs }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: Legacy.self)
        let threshold = try c.decodeIfPresent(Float.self, forKey: .thresholdDb)
            ?? old.decodeIfPresent(Float.self, forKey: .thresholdDB) ?? -18
        // Apple's compressor has no fixed ratio. Match the old nominal excursion at 0 dBFS.
        let legacyRoom = try old.decodeIfPresent(Float.self, forKey: .ratio).map { -threshold / max(1, $0) }
        try self.init(
            isEnabled: c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            thresholdDb: threshold,
            headRoomDb: c.decodeIfPresent(Float.self, forKey: .headRoomDb) ?? legacyRoom ?? 6,
            attackSec: c.decodeIfPresent(Float.self, forKey: .attackSec)
                ?? (old.decodeIfPresent(Float.self, forKey: .attackMs) ?? 10) / 1_000,
            releaseSec: c.decodeIfPresent(Float.self, forKey: .releaseSec)
                ?? (old.decodeIfPresent(Float.self, forKey: .releaseMs) ?? 100) / 1_000,
            makeupGainDb: c.decodeIfPresent(Float.self, forKey: .makeupGainDb) ?? 0)
    }
}

public struct ReverbSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var wetDryMix: Float { didSet { wetDryMix = wetDryMix.limited(to: 0...100) } }
    public var spaceSize: Float { didSet { spaceSize = spaceSize.limited(to: 0...100) } }
    public var preDelayMs: Float { didSet { preDelayMs = preDelayMs.limited(to: 0...80) } }
    public var brightness: Float { didSet { brightness = brightness.limited(to: 0...100) } }
    public var isAudible: Bool { isEnabled && wetDryMix > 0 }

    public init(isEnabled: Bool = false, wetDryMix: Float = 0, spaceSize: Float = 0,
                preDelayMs: Float = 0, brightness: Float = 50) {
        self.isEnabled = isEnabled
        self.wetDryMix = wetDryMix.limited(to: 0...100)
        self.spaceSize = spaceSize.limited(to: 0...100)
        self.preDelayMs = preDelayMs.limited(to: 0...80)
        self.brightness = brightness.limited(to: 0...100)
    }

    /// P0–P2 used a normalized mix with a fixed medium hall.
    public init(mix: Float) {
        self.init(isEnabled: mix > 0, wetDryMix: mix * 100, spaceSize: mix > 0 ? 50 : 0)
    }

    private enum Legacy: CodingKey { case mix }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: Legacy.self)
        let mix = try old.decodeIfPresent(Float.self, forKey: .mix) ?? 0
        let wet = try c.decodeIfPresent(Float.self, forKey: .wetDryMix) ?? mix * 100
        try self.init(
            isEnabled: c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? (wet > 0),
            wetDryMix: wet, spaceSize: c.decodeIfPresent(Float.self, forKey: .spaceSize) ?? (mix > 0 ? 50 : 0),
            preDelayMs: c.decodeIfPresent(Float.self, forKey: .preDelayMs) ?? 0,
            brightness: c.decodeIfPresent(Float.self, forKey: .brightness) ?? 50)
    }
}

public struct VocalFXState: Codable, Equatable, Sendable {
    public static let flatBands: [EQBandSettings] = [
        .init(frequency: 100, q: 0.707, isEnabled: false, filterType: .lowShelf),
        .init(frequency: 320, isEnabled: false),
        .init(frequency: 3_500, isEnabled: false),
        .init(frequency: 10_000, q: 0.707, isEnabled: false, filterType: .highShelf)
    ]

    public private(set) var presetID: VocalFXPresetID
    public private(set) var modifiedFrom: VocalFXPresetID?
    public var gate: NoiseGateSettings { didSet { if gate != oldValue { markCustom() } } }
    public var eqBands: [EQBandSettings] {
        didSet {
            if eqBands.count != 4 { eqBands = Self.fourBands(eqBands) }
            if eqBands != oldValue { markCustom() }
        }
    }
    public var compressor: CompressorSettings { didSet { if compressor != oldValue { markCustom() } } }
    public var reverb: ReverbSettings { didSet { if reverb != oldValue { markCustom() } } }

    public init(gate: NoiseGateSettings = .init(), eqBands: [EQBandSettings] = flatBands,
                compressor: CompressorSettings = .init(), reverb: ReverbSettings = .init()) {
        self.gate = gate
        self.eqBands = Self.fourBands(eqBands)
        self.compressor = compressor
        self.reverb = reverb
        let dry = gate == .init() && self.eqBands == Self.flatBands && compressor == .init() && reverb == .init()
        presetID = dry ? .dry : .custom
    }

    public init(presetID: VocalFXPresetID) {
        self = VocalFXPreset.builtIns.first { $0.id == presetID }?.state ?? .init()
        self.presetID = presetID
    }

    // Only catalog entries assign a built-in ID to a new set of parameters.
    init(builtIn id: VocalFXPresetID, gate: NoiseGateSettings = .init(), eqBands: [EQBandSettings],
         compressor: CompressorSettings, reverb: ReverbSettings) {
        self.init(gate: gate, eqBands: eqBands, compressor: compressor, reverb: reverb)
        presetID = id
    }

    private static func fourBands(_ bands: [EQBandSettings]) -> [EQBandSettings] {
        if bands.count == 4 { return bands }
        return Array(bands.prefix(4)) + flatBands.dropFirst(bands.count)
    }

    private mutating func markCustom() {
        if presetID != .custom { modifiedFrom = presetID }
        presetID = .custom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decodeIfPresent(VocalFXPresetID.self, forKey: .presetID)
        let defaults = VocalFXState(presetID: id ?? .dry)
        try self.init(
            gate: c.decodeIfPresent(NoiseGateSettings.self, forKey: .gate) ?? defaults.gate,
            eqBands: c.decodeIfPresent([EQBandSettings].self, forKey: .eqBands) ?? defaults.eqBands,
            compressor: c.decodeIfPresent(CompressorSettings.self, forKey: .compressor) ?? defaults.compressor,
            reverb: c.decodeIfPresent(ReverbSettings.self, forKey: .reverb) ?? defaults.reverb)
        if let id { presetID = id }
        if presetID == .custom { modifiedFrom = try c.decodeIfPresent(VocalFXPresetID.self, forKey: .modifiedFrom) }
    }
}
