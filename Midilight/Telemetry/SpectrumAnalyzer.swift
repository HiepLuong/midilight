import Accelerate
import Foundation

/// Zero-allocation per-frame audio analyzer using `Accelerate/vDSP_fft_zrip`.
/// Produces a 64-bin logarithmic spectrum (~27.5 Hz – 8 kHz), 256-sample waveform,
/// and smoothed RMS / Bass / Mid / Treble energy metrics.
public final class SpectrumAnalyzer: @unchecked Sendable {
    public static let fftSize = 1024
    public static let halfFFT = fftSize / 2
    public static let spectrumBins = 64
    public static let waveformSamples = 256

    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup

    // Pre-allocated scratch buffers (zero heap allocations in `analyze`)
    private var leftPCM: [Float]
    private var rightPCM: [Float]
    private var monoWindowed: [Float]
    private var hannWindow: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]
    private var magnitudes: [Float]
    private var binStartIndices: [Int]
    private var binEndIndices: [Int]

    // Outputs (updated in-place each frame)
    public private(set) var spectrum64: [Float]
    public private(set) var waveform256: [Float]
    public private(set) var rmsEnergy: Float = 0
    public private(set) var bassEnergy: Float = 0
    public private(set) var midEnergy: Float = 0
    public private(set) var trebleEnergy: Float = 0

    public init(sampleRate: Double = 44100.0) {
        self.log2n = vDSP_Length(log2(Double(Self.fftSize)))
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!

        self.leftPCM = [Float](repeating: 0, count: Self.fftSize)
        self.rightPCM = [Float](repeating: 0, count: Self.fftSize)
        self.monoWindowed = [Float](repeating: 0, count: Self.fftSize)
        self.hannWindow = [Float](repeating: 0, count: Self.fftSize)
        self.realPart = [Float](repeating: 0, count: Self.halfFFT)
        self.imagPart = [Float](repeating: 0, count: Self.halfFFT)
        self.magnitudes = [Float](repeating: 0, count: Self.halfFFT)
        self.spectrum64 = [Float](repeating: 0, count: Self.spectrumBins)
        self.waveform256 = [Float](repeating: 0, count: Self.waveformSamples)

        vDSP_hann_window(&hannWindow, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))

        // Precompute logarithmic frequency bin ranges (~27.5 Hz to 8000 Hz)
        var starts = [Int](repeating: 0, count: Self.spectrumBins)
        var ends = [Int](repeating: 1, count: Self.spectrumBins)
        let minFreq = 27.5
        let maxFreq = 8000.0
        let binHz = sampleRate / Double(Self.fftSize)
        for i in 0..<Self.spectrumBins {
            let f0 = minFreq * pow(maxFreq / minFreq, Double(i) / Double(Self.spectrumBins))
            let f1 = minFreq * pow(maxFreq / minFreq, Double(i + 1) / Double(Self.spectrumBins))
            let idx0 = max(1, min(Self.halfFFT - 1, Int(floor(f0 / binHz))))
            let idx1 = max(idx0 + 1, min(Self.halfFFT, Int(ceil(f1 / binHz))))
            starts[i] = idx0
            ends[i] = idx1
        }
        self.binStartIndices = starts
        self.binEndIndices = ends
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    /// Reads the latest 1024 stereo frames from `ringBuffer` and updates spectrum, waveform, and bands in-place.
    public func analyze(from ringBuffer: AudioRingBuffer, deltaTime: Float) {
        leftPCM.withUnsafeMutableBufferPointer { lPtr in
            rightPCM.withUnsafeMutableBufferPointer { rPtr in
                ringBuffer.readLatest(count: Self.fftSize, intoLeft: lPtr.baseAddress!, intoRight: rPtr.baseAddress!)
            }
        }

        // Mix stereo -> mono
        var half: Float = 0.5
        vDSP_vadd(leftPCM, 1, rightPCM, 1, &monoWindowed, 1, vDSP_Length(Self.fftSize))
        vDSP_vsmul(monoWindowed, 1, &half, &monoWindowed, 1, vDSP_Length(Self.fftSize))

        // Extract 256-sample waveform (most recent 256 samples, strided from 1024)
        let strideStep = Self.fftSize / Self.waveformSamples
        for i in 0..<Self.waveformSamples {
            waveform256[i] = monoWindowed[i * strideStep]
        }

        // RMS energy
        var rms: Float = 0
        vDSP_rmsqv(monoWindowed, 1, &rms, vDSP_Length(Self.fftSize))
        let targetRMS = min(1.0, rms * 3.5)
        let smoothAlpha = min(1.0, deltaTime * 14.0)
        rmsEnergy += (targetRMS - rmsEnergy) * smoothAlpha

        // Apply Hann window
        vDSP_vmul(monoWindowed, 1, hannWindow, 1, &monoWindowed, 1, vDSP_Length(Self.fftSize))

        // Pack real input into split complex & run in-place real FFT
        realPart.withUnsafeMutableBufferPointer { rBuf in
            imagPart.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                monoWindowed.withUnsafeBytes { rawBytes in
                    let complexPtr = rawBytes.bindMemory(to: DSPComplex.self).baseAddress!
                    vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(Self.halfFFT))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(Self.halfFFT))
            }
        }

        // Normalize into 64 log-spaced dB-scaled bins with smooth attack/decay
        let scale: Float = 1.0 / Float(Self.fftSize * Self.fftSize)
        let decayRate = expf(-deltaTime * 9.0)
        var bassAcc: Float = 0
        var midAcc: Float = 0
        var trebleAcc: Float = 0

        for b in 0..<Self.spectrumBins {
            let s = binStartIndices[b]
            let e = binEndIndices[b]
            var peak: Float = 0
            for k in s..<e {
                let m = magnitudes[k] * scale
                if m > peak { peak = m }
            }
            // Convert power to perceptual [0, 1] range (-65 dB floor to 0 dB)
            let db = 10.0 * log10f(max(peak, 1e-8))
            let norm = max(0.0, min(1.0, (db + 65.0) / 55.0))
            let prev = spectrum64[b] * decayRate
            let value = norm > prev ? (prev + (norm - prev) * 0.65) : prev
            spectrum64[b] = value

            if b < 16 {
                bassAcc += value
            } else if b < 42 {
                midAcc += value
            } else {
                trebleAcc += value
            }
        }

        bassEnergy += ((bassAcc / 16.0) - bassEnergy) * smoothAlpha
        midEnergy += ((midAcc / 26.0) - midEnergy) * smoothAlpha
        trebleEnergy += ((trebleAcc / 22.0) - trebleEnergy) * smoothAlpha
    }

    public func reset() {
        for i in 0..<Self.spectrumBins { spectrum64[i] = 0 }
        for i in 0..<Self.waveformSamples { waveform256[i] = 0 }
        rmsEnergy = 0
        bassEnergy = 0
        midEnergy = 0
        trebleEnergy = 0
    }
}
