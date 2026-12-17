import Metal
import XCTest
@testable import Midilight

final class TelemetryTests: XCTestCase {

    func testSpectrumAnalyzerDetectsSineWaveEnergy() {
        let ring = AudioRingBuffer(capacity: 4096)
        let analyzer = SpectrumAnalyzer(sampleRate: 44100.0)

        // Feed a 440 Hz sine wave (A4)
        let n = 1024
        var pcm = [Float](repeating: 0, count: n)
        for i in 0..<n {
            pcm[i] = sinf(2.0 * Float.pi * 440.0 * Float(i) / 44100.0) * 0.5
        }
        pcm.withUnsafeBufferPointer { ptr in
            ring.write(left: ptr.baseAddress!, right: ptr.baseAddress!, frameCount: n)
        }

        analyzer.analyze(from: ring, deltaTime: 1.0 / 60.0)
        XCTAssertGreaterThan(analyzer.rmsEnergy, 0.05)
        XCTAssertGreaterThan(analyzer.midEnergy, 0.01)
        XCTAssertEqual(analyzer.spectrum64.count, 64)
        XCTAssertEqual(analyzer.waveform256.count, 256)
    }

    func testMIDIStateBufferAttackDecayAndCentroid() {
        let midi = MIDIStateBuffer()
        midi.noteOn(pitch: 60, velocity: 120) // Middle C (index 39)
        let active = midi.stepFrame(deltaTime: 1.0 / 60.0)
        XCTAssertTrue(active)
        XCTAssertGreaterThan(midi.keyEnergy[60 - 21], 0.5)
        XCTAssertGreaterThan(midi.onsetImpulse, 0.1)
        XCTAssertGreaterThan(midi.pitchCentroid, 0.2)

        midi.noteOff(pitch: 60)
        for _ in 0..<120 {
            _ = midi.stepFrame(deltaTime: 1.0 / 60.0)
        }
        XCTAssertLessThan(midi.keyEnergy[60 - 21], 0.05)
    }

    func testAllSevenBuiltInMetalShadersPresent() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available in test environment")
        }
        let lib = try XCTUnwrap(device.makeDefaultLibrary())
        let expectedFunctions = [
            "vs_fullscreen",
            "fs_piano_cascade",
            "fs_studio_oscilloscope",
            "fs_radial_spectrum",
            "vs_spiral_vortex",
            "vs_emerald_wave",
            "vs_bokeh_quad",
            "vs_fur_sphere",
            "fs_colored_line",
            "fs_soft_point",
            "fs_bokeh_quad",
            "fs_crossfade",
            "fs_blit",
        ]
        for fn in expectedFunctions {
            XCTAssertNotNil(lib.makeFunction(name: fn), "Missing Metal function '\(fn)'")
        }
    }
}
