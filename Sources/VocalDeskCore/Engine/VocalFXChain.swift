import AudioToolbox
import AVFAudio
import Foundation

public struct VocalFXPreset: Identifiable, Sendable {
    public var id: VocalFXPresetID { state.presetID }
    public let name: String
    public let state: VocalFXState

    public static let dry = VocalFXPreset(name: "原声干声", state: .init())

    public static let clear = VocalFXPreset(name: "清澈人声", state: .init(
        builtIn: .clear,
        gate: .init(isEnabled: true, thresholdDb: -54, attackMs: 1.5, releaseMs: 120, reductionDb: 14),
        eqBands: [
            .init(frequency: 100, q: 0.707, filterType: .highPass),
            .init(frequency: 260, gainDb: -2.5, q: 1.2),
            .init(frequency: 3_800, gainDb: 3.0, q: 1.0),
            .init(frequency: 11_000, gainDb: 3.2, q: 0.707, filterType: .highShelf)
        ],
        compressor: .init(isEnabled: true, thresholdDb: -18, headRoomDb: 8,
                          attackSec: 0.012, releaseSec: 0.14, makeupGainDb: 2.5),
        reverb: .init(isEnabled: true, wetDryMix: 14, spaceSize: 24, preDelayMs: 14, brightness: 82)))

    public static let ktv = VocalFXPreset(name: "KTV 模式", state: .init(
        builtIn: .ktv,
        eqBands: [
            .init(frequency: 120, gainDb: -1, q: 0.707, filterType: .lowShelf),
            .init(frequency: 320, gainDb: -1.5, q: 1.1),
            .init(frequency: 3_500, gainDb: 2.5, q: 0.9),
            .init(frequency: 10_000, gainDb: 2, q: 0.707, filterType: .highShelf)
        ],
        compressor: .init(isEnabled: true, thresholdDb: -16, headRoomDb: 10,
                          attackSec: 0.016, releaseSec: 0.16, makeupGainDb: 2),
        reverb: .init(isEnabled: true, wetDryMix: 38, spaceSize: 68, preDelayMs: 28, brightness: 72)))

    public static let studio = VocalFXPreset(name: "录音棚模式", state: .init(
        builtIn: .studio,
        gate: .init(isEnabled: true, thresholdDb: -52, attackMs: 1.5, releaseMs: 140, reductionDb: 18),
        eqBands: [
            .init(frequency: 90, q: 0.707, filterType: .highPass),
            .init(frequency: 280, gainDb: -2, q: 1.25),
            .init(frequency: 4_200, gainDb: 1.75, q: 1),
            .init(frequency: 11_000, gainDb: 1.25, q: 0.707, filterType: .highShelf)
        ],
        compressor: .init(isEnabled: true, thresholdDb: -20, headRoomDb: 5,
                          attackSec: 0.008, releaseSec: 0.095, makeupGainDb: 3),
        reverb: .init(isEnabled: true, wetDryMix: 16, spaceSize: 28, preDelayMs: 12, brightness: 58)))

    public static let bathroom = VocalFXPreset(name: "浴室模式", state: .init(
        builtIn: .bathroom,
        eqBands: [
            .init(frequency: 110, q: 0.707, filterType: .highPass),
            .init(frequency: 520, gainDb: 1.5, q: 1.4),
            .init(frequency: 2_800, gainDb: 2, q: 1.1),
            .init(frequency: 8_500, gainDb: 3, q: 0.707, filterType: .highShelf)
        ],
        compressor: .init(isEnabled: true, thresholdDb: -15, headRoomDb: 12,
                          attackSec: 0.02, releaseSec: 0.2, makeupGainDb: 1),
        reverb: .init(isEnabled: true, wetDryMix: 52, spaceSize: 82, preDelayMs: 18, brightness: 85)))

    public static let builtIns: [Self] = [.dry, .clear, .ktv, .studio, .bathroom]
}

/// RBJ Audio EQ Cookbook, with Q (not shelf slope) as the independent variable.
/// Compile once per edit, then sample the cascade along the logarithmic display axis.
/// https://www.w3.org/TR/audio-eq-cookbook/
public struct BiquadFrequencyResponse: Sendable {
    private struct Polynomial: Sendable {
        let sum, middle, difference: Double

        init(_ c0: Double, _ c1: Double, _ c2: Double) {
            sum = c0 + c2
            middle = c1
            difference = c0 - c2
        }

        // Multiplying by e^jw preserves magnitude and leaves only one sin/cos pair.
        func power(cosine: Double, sine: Double) -> Double {
            let real = middle + sum * cosine
            let imaginary = difference * sine
            return real * real + imaginary * imaginary
        }
    }

    private struct Section: Sendable {
        let b, a: Polynomial

        init(_ band: EQBandSettings, radiansPerHz: Double) {
            let omega = Double(band.frequency) * radiansPerHz
            let c = cos(omega)
            let alpha = sin(omega) / (2 * Double(band.q))
            let A = pow(10, Double(band.gainDb) / 40)
            let beta = 2 * sqrt(A) * alpha
            let p = A + 1, m = A - 1
            switch band.filterType {
            case .highPass:
                b = Polynomial((1 + c) / 2, -(1 + c), (1 + c) / 2)
                a = Polynomial(1 + alpha, -2 * c, 1 - alpha)
            case .parametric:
                b = Polynomial(1 + alpha * A, -2 * c, 1 - alpha * A)
                a = Polynomial(1 + alpha / A, -2 * c, 1 - alpha / A)
            case .lowShelf:
                b = Polynomial(A * (p - m * c + beta), 2 * A * (m - p * c), A * (p - m * c - beta))
                a = Polynomial(p + m * c + beta, -2 * (m + p * c), p + m * c - beta)
            case .highShelf:
                b = Polynomial(A * (p + m * c + beta), -2 * A * (m + p * c), A * (p + m * c - beta))
                a = Polynomial(p - m * c + beta, 2 * (m - p * c), p - m * c - beta)
            }
        }
    }

    private let radiansPerHz: Double
    private let sections: [Section]

    public init(bands: [EQBandSettings], sampleRate: Double = Project.renderSampleRate) {
        let scale = 2 * Double.pi / sampleRate
        radiansPerHz = scale
        sections = bands.filter(\.isEnabled).map { Section($0, radiansPerHz: scale) }
    }

    public func magnitudeDb(at frequency: Double) -> Double {
        let omega = frequency * radiansPerHz
        let c = cos(omega), s = sin(omega)
        let power = sections.reduce(1.0) { result, section in
            result * section.b.power(cosine: c, sine: s) / section.a.power(cosine: c, sine: s)
        }
        return 10 * log10(power)
    }
}

/// One instance per source, owned by its render callback. Reset only while stopped.
/// The snapshot carries immutable coefficients so a control edit never races the envelope.
final class NoiseGateDSP {
    struct Parameters: Sendable {
        let enabled: Bool
        let threshold, floor, attack, release, decay: Float

        init(_ settings: NoiseGateSettings, sampleRate: Double = Project.renderSampleRate) {
            func coefficient(_ ms: Float) -> Float { Float(exp(-1_000 / (Double(ms) * sampleRate))) }
            enabled = settings.isEnabled
            threshold = pow(10, settings.thresholdDb / 20)
            floor = pow(10, -settings.reductionDb / 20)
            attack = 1 - coefficient(settings.isEnabled ? settings.attackMs : 2)
            release = 1 - coefficient(settings.releaseMs)
            decay = coefficient(min(20, settings.releaseMs * 0.25))
        }
    }

    private var peak: Float = 0
    private var gain: Float = 1
    private var open = false
    private var initial = true

    func reset() {
        peak = 0
        gain = 1
        open = false
        initial = true
    }

    func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                 frames: Int, parameters p: Parameters) {
        if !p.enabled, gain == 1 {
            initial = false
            peak = 0
            open = false
            return
        }
        for i in 0..<frames {
            // Stereo-linked peak detector and 3 dB hysteresis avoid chatter at zero crossings.
            peak = max(max(abs(left[i]), abs(right[i])), peak * p.decay)
            open = !p.enabled || peak >= p.threshold * (open ? 0.7071 : 1)
            let target: Float = open ? 1 : p.floor
            if initial {
                gain = target
                initial = false
            }
            let difference = target - gain
            gain += difference * (difference > 0 ? p.attack : p.release)
            if abs(difference) < 0.00001 { gain = target }
            left[i] *= gain
            right[i] *= gain
        }
    }
}

/// One fixed topology per track, including dry tracks. The source runs the gate before
/// these nodes. The only split is AFTER dynamics, so both paths pull the same frames.
final class VocalFXChain {
    let gate = NoiseGateDSP()
    let output = AVAudioMixerNode()
    private let eq = AVAudioUnitEQ(numberOfBands: 4)
    private let compressor = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
    private let dry = AVAudioMixerNode()
    private let delay = AVAudioUnitDelay()
    private let reverb = AVAudioUnitReverb()
    private let brightness = AVAudioUnitEQ(numberOfBands: 1)
    private let wet = AVAudioMixerNode()
    private let sum = AVAudioMixerNode()
    private let boost = AVAudioUnitEQ(numberOfBands: 1)
    private var current: VocalFXState?

    func attach(to engine: AVAudioEngine, source: AVAudioSourceNode, state: VocalFXState) throws {
        let nodes: [AVAudioNode] = [source, eq, compressor, dry, delay, reverb, brightness, wet, sum, boost, output]
        for node in nodes { engine.attach(node) }
        try engine.connectProject(source, to: eq)
        try engine.connectProject(eq, to: compressor)
        let paths = [AVAudioConnectionPoint(node: dry, bus: 0), AVAudioConnectionPoint(node: delay, bus: 0)]
        try engine.connectProject(compressor, to: paths)
        try engine.connectProject(dry, to: sum)
        try engine.connectProject(delay, to: reverb)
        try engine.connectProject(reverb, to: brightness)
        try engine.connectProject(brightness, to: wet)
        try engine.connectProject(wet, to: sum)
        try engine.connectProject(sum, to: boost)
        try engine.connectProject(boost, to: output)
        try engine.connectProject(output, to: engine.mainMixerNode)

        boost.bands[0].bypass = true
        boost.bypass = true
        delay.feedback = 0
        delay.wetDryMix = 100
        delay.lowPassCutoff = 20_000
        let shelf = brightness.bands[0]
        shelf.filterType = .highShelf
        shelf.frequency = 4_500
        shelf.bypass = false
        // Disable the AU's default expander. The stereo-linked gate is the only noise control.
        try setDynamics(kDynamicsProcessorParam_ExpansionRatio, 1)
        try update(state)
    }

    /// The sum's mixing controls target the input of our fixed stereo output mixer.
    /// The main mixer can reset initial pan during setup, and outputVolume ramps
    /// over a whole render block. Keep gain above unity on the flat post-FX EQ.
    func setFader(_ fader: TrackFader) {
        let volume = min(1, fader.volume)
        let gain = 20 * log10(max(1, fader.volume))
        if boost.globalGain != gain { boost.globalGain = gain }
        if boost.bypass != (gain == 0) { boost.bypass = gain == 0 }
        if sum.volume != volume { sum.volume = volume }
        if sum.pan != fader.pan { sum.pan = fader.pan }
    }

    func update(_ state: VocalFXState) throws {
        if current?.eqBands != state.eqBands {
            for (index, band) in state.eqBands.enumerated() where current?.eqBands[index] != band {
                configure(eq.bands[index], band)
            }
            let bypass = !state.eqBands.contains(where: \.isEnabled)
            if eq.bypass != bypass { eq.bypass = bypass }
        }
        let dynamics = state.compressor
        if current?.compressor != dynamics {
            try setDynamics(kDynamicsProcessorParam_Threshold, dynamics.thresholdDb)
            try setDynamics(kDynamicsProcessorParam_HeadRoom, dynamics.headRoomDb)
            try setDynamics(kDynamicsProcessorParam_AttackTime, dynamics.attackSec)
            try setDynamics(kDynamicsProcessorParam_ReleaseTime, dynamics.releaseSec)
            try setDynamics(kDynamicsProcessorParam_OverallGain, dynamics.makeupGainDb)
            if current?.compressor.isEnabled != dynamics.isEnabled { compressor.bypass = !dynamics.isEnabled }
        }
        if current?.reverb != state.reverb { updateSpace(state.reverb) }
        current = state
    }

    private func setDynamics(_ id: AudioUnitParameterID, _ value: Float) throws {
        let status = AudioUnitSetParameter(compressor.audioUnit, id, kAudioUnitScope_Global, 0, value, 0)
        guard status == noErr else { throw AudioError.renderFailed }
    }

    private func configure(_ unit: AVAudioUnitEQFilterParameters, _ band: EQBandSettings) {
        // The non-resonant high-pass and shelf types ignore bandwidth.
        let type: AVAudioUnitEQFilterType
        switch band.filterType {
        case .highPass: type = .resonantHighPass
        case .lowShelf: type = .resonantLowShelf
        case .parametric: type = .parametric
        case .highShelf: type = .resonantHighShelf
        }
        if unit.filterType != type { unit.filterType = type }
        unit.frequency = band.frequency
        let omega = 2 * Double.pi * Double(band.frequency) / Project.renderSampleRate
        let octaves = 2 * asinh(0.5 / Double(band.q)) * sin(omega) / (omega * log(2))
        unit.bandwidth = Float(min(5, max(0.05, octaves)))
        if band.filterType != .highPass { unit.gain = band.gainDb }
        unit.bypass = !band.isEnabled
    }

    static func room(for size: Float) -> AVAudioUnitReverbPreset {
        switch size {
        case ..<20: return .smallRoom
        case ..<40: return .mediumRoom
        case ..<60: return .mediumHall
        case ..<80: return .largeHall
        default: return .cathedral
        }
    }

    static func levels(for settings: ReverbSettings) -> (dry: Float, wet: Float) {
        guard settings.isAudible else { return (1, 0) }
        let angle = Double(settings.wetDryMix) * .pi / 200
        let roomGain = 0.7 + 0.3 * settings.spaceSize / 100
        return (settings.wetDryMix == 100 ? 0 : Float(cos(angle)), Float(sin(angle)) * roomGain)
    }

    private func updateSpace(_ settings: ReverbSettings) {
        let old = current?.reverb
        let room = Self.room(for: settings.spaceSize)
        // Avoid clearing a running tail on edits within the same room.
        let roomChanged = old.map { Self.room(for: $0.spaceSize) } != room
        if roomChanged {
            reverb.loadFactoryPreset(room)
            reverb.wetDryMix = 100
        }
        if old?.preDelayMs != settings.preDelayMs {
            delay.delayTime = Double(settings.preDelayMs) / 1_000
        }
        if old?.brightness != settings.brightness {
            brightness.bands[0].gain = (settings.brightness - 50) * 0.2
        }
        if old?.isAudible != settings.isAudible || old?.preDelayMs != settings.preDelayMs {
            delay.bypass = !settings.isAudible || settings.preDelayMs == 0
        }
        if roomChanged || old?.isAudible != settings.isAudible {
            reverb.bypass = !settings.isAudible
            brightness.bypass = !settings.isAudible
        }
        let levels = Self.levels(for: settings)
        if dry.outputVolume != levels.dry { dry.outputVolume = levels.dry }
        if wet.outputVolume != levels.wet { wet.outputVolume = levels.wet }
    }
}
