import Foundation
import simd

/// 16-byte aligned uniform block shared identically between Swift and Metal shaders.
public struct VisualizerFrameUniforms {
    public var time: Float = 0
    public var deltaTime: Float = 1.0 / 60.0
    public var resolution: SIMD2<Float> = SIMD2<Float>(1280, 720)

    public var rmsEnergy: Float = 0
    public var bassEnergy: Float = 0
    public var midEnergy: Float = 0
    public var trebleEnergy: Float = 0

    public var onsetImpulse: Float = 0
    public var sustainAmount: Float = 0
    public var pitchCentroid: Float = 0.5
    public var crossfadeAlpha: Float = 1.0

    public var primaryColor: SIMD4<Float> = SIMD4<Float>(0.3, 0.64, 1.0, 1.0)
    public var secondaryColor: SIMD4<Float> = SIMD4<Float>(0.61, 0.42, 1.0, 1.0)
    public var accentColor: SIMD4<Float> = SIMD4<Float>(1.0, 0.88, 0.51, 1.0)

    public var feedbackDecay: Float = 0.85
    public var motionSpeed: Float = 1.0
    public var audioSensitivity: Float = 1.0
    public var midiSensitivity: Float = 1.0

    public var sustainGlow: Float = 0.9
    public var lookaheadNoteCount: UInt32 = 0
    public var presetIndex: UInt32 = 0
    public var isPlaying: UInt32 = 0

    public init() {}
}

/// GPU-side representation of an upcoming note in the 3.0s Piano Cascade lookahead buffer.
public struct LookaheadNoteGPU {
    public var startTimeOffset: Float = 0
    public var duration: Float = 0
    public var midiPitch: Float = 60
    public var velocity: Float = 0.8
    public var isBlackKey: Float = 0
    public var pad0: Float = 0
    public var pad1: Float = 0
    public var pad2: Float = 0

    public init(
        startTimeOffset: Float = 0,
        duration: Float = 0,
        midiPitch: Float = 60,
        velocity: Float = 0.8,
        isBlackKey: Float = 0
    ) {
        self.startTimeOffset = startTimeOffset
        self.duration = duration
        self.midiPitch = midiPitch
        self.velocity = velocity
        self.isBlackKey = isBlackKey
    }
}
