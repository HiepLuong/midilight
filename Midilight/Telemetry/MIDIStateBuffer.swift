import Foundation
import os

/// Low-overhead real-time MIDI state accumulator bridging `MIDIPlaybackScheduler` to the Metal renderer.
/// Tracks all 88 piano keys (MIDI 21...108), onset impulse, sustain pedal (CC64), and pitch centroid.
public final class MIDIStateBuffer: @unchecked Sendable {
    public static let keyCount = 88
    public static let lowestPitch: Int = 21  // A0
    public static let highestPitch: Int = 108 // C8

    private var lock = os_unfair_lock_s()
    private var heldKeys = [Bool](repeating: false, count: keyCount)
    private var keyEnergyRaw = [Float](repeating: 0, count: keyCount)
    private var onsetRaw: Float = 0
    private var sustainTarget: Float = 0

    // Smoothed snapshot owned by the render thread
    public private(set) var keyEnergy = [Float](repeating: 0, count: keyCount)
    public private(set) var onsetImpulse: Float = 0
    public private(set) var sustainAmount: Float = 0
    public private(set) var pitchCentroid: Float = 0.5

    public init() {}

    /// Called from the MIDI scheduler queue. Zero heap allocations.
    @inline(__always)
    public func noteOn(pitch: UInt8, velocity: UInt8) {
        let idx = Int(pitch) - Self.lowestPitch
        guard idx >= 0 && idx < Self.keyCount else { return }
        let velNorm = max(0.15, Float(velocity) / 127.0)

        os_unfair_lock_lock(&lock)
        heldKeys[idx] = true
        keyEnergyRaw[idx] = max(keyEnergyRaw[idx], velNorm)
        onsetRaw = min(1.5, onsetRaw + velNorm * 0.55)
        os_unfair_lock_unlock(&lock)
    }

    /// Called from the MIDI scheduler queue. Zero heap allocations.
    @inline(__always)
    public func noteOff(pitch: UInt8) {
        let idx = Int(pitch) - Self.lowestPitch
        guard idx >= 0 && idx < Self.keyCount else { return }

        os_unfair_lock_lock(&lock)
        heldKeys[idx] = false
        os_unfair_lock_unlock(&lock)
    }

    /// Called from the MIDI scheduler queue. Zero heap allocations.
    @inline(__always)
    public func setSustain(value: UInt8) {
        let norm = Float(value) / 127.0
        os_unfair_lock_lock(&lock)
        sustainTarget = norm
        os_unfair_lock_unlock(&lock)
    }

    public func reset() {
        os_unfair_lock_lock(&lock)
        for i in 0..<Self.keyCount {
            heldKeys[i] = false
            keyEnergyRaw[i] = 0
        }
        onsetRaw = 0
        sustainTarget = 0
        os_unfair_lock_unlock(&lock)

        for i in 0..<Self.keyCount { keyEnergy[i] = 0 }
        onsetImpulse = 0
        sustainAmount = 0
        pitchCentroid = 0.5
    }

    /// Called once per frame on the render thread to advance decay and compute pitchCentroid.
    public func stepFrame(deltaTime: Float) -> Bool {
        let dt = min(0.05, max(0.001, deltaTime))

        os_unfair_lock_lock(&lock)
        let sustain = sustainTarget
        let heldDecay = expf(-dt * 1.1)
        let releaseDecay = expf(-dt * (sustain > 0.5 ? 2.2 : 7.5))

        var weightedSum: Float = 0
        var totalEnergy: Float = 0
        var maxKey: Float = 0

        for i in 0..<Self.keyCount {
            let decay = heldKeys[i] ? heldDecay : releaseDecay
            let e = keyEnergyRaw[i] * decay
            let clean = e < 0.002 ? 0.0 : e
            keyEnergyRaw[i] = clean
            keyEnergy[i] = clean

            if clean > 0.01 {
                weightedSum += Float(i) / Float(Self.keyCount - 1) * clean
                totalEnergy += clean
                if clean > maxKey { maxKey = clean }
            }
        }

        onsetRaw *= expf(-dt * 12.0)
        if onsetRaw < 0.002 { onsetRaw = 0 }
        onsetImpulse = min(1.0, onsetRaw)
        os_unfair_lock_unlock(&lock)

        sustainAmount += (sustain - sustainAmount) * min(1.0, dt * 10.0)
        if totalEnergy > 0.01 {
            let targetCentroid = weightedSum / totalEnergy
            pitchCentroid += (targetCentroid - pitchCentroid) * min(1.0, dt * 6.0)
        }

        return maxKey > 0.005 || onsetImpulse > 0.005
    }
}
