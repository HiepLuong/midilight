import Foundation

/// Zero-allocation, lock-free Single-Producer / Single-Consumer stereo PCM ring buffer.
/// Producer: AVAudioMixerNode render tap.
/// Consumer: Visualizer render loop (vDSP FFT & waveform extraction).
public final class AudioRingBuffer: @unchecked Sendable {
    public let capacity: Int
    private let mask: Int
    private let leftBuffer: UnsafeMutablePointer<Float>
    private let rightBuffer: UnsafeMutablePointer<Float>
    private let writeIndexPtr: UnsafeMutablePointer<Int64>

    /// Capacity must be a power of two (defaults to 8192 frames).
    public init(capacity: Int = 8192) {
        let pow2 = max(1024, 1 << Int(ceil(log2(Double(capacity)))))
        self.capacity = pow2
        self.mask = pow2 - 1
        self.leftBuffer = .allocate(capacity: pow2)
        self.rightBuffer = .allocate(capacity: pow2)
        self.leftBuffer.initialize(repeating: 0, count: pow2)
        self.rightBuffer.initialize(repeating: 0, count: pow2)
        self.writeIndexPtr = .allocate(capacity: 1)
        self.writeIndexPtr.initialize(to: 0)
    }

    deinit {
        leftBuffer.deallocate()
        rightBuffer.deallocate()
        writeIndexPtr.deallocate()
    }

    /// Real-time audio thread writer. Performs zero heap allocations and no locks.
    @inline(__always)
    public func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frameCount: Int) {
        guard frameCount > 0 else { return }
        var w = Int(midilight_atomic_load_acquire(writeIndexPtr))
        let m = mask
        let lBuf = leftBuffer
        let rBuf = rightBuffer

        if let right = right {
            for i in 0..<frameCount {
                let idx = (w &+ i) & m
                lBuf[idx] = left[i]
                rBuf[idx] = right[i]
            }
        } else {
            for i in 0..<frameCount {
                let idx = (w &+ i) & m
                let s = left[i]
                lBuf[idx] = s
                rBuf[idx] = s
            }
        }
        w &+= frameCount
        midilight_atomic_store_release(writeIndexPtr, Int64(w))
    }

    /// Consumer reads the most recent `count` frames into pre-allocated destination pointers.
    /// Performs zero heap allocations and no locks.
    @inline(__always)
    public func readLatest(count: Int, intoLeft dstLeft: UnsafeMutablePointer<Float>, intoRight dstRight: UnsafeMutablePointer<Float>) {
        let clampedCount = min(count, capacity)
        let w = Int(midilight_atomic_load_acquire(writeIndexPtr))
        let start = w &- clampedCount
        let m = mask
        let lBuf = leftBuffer
        let rBuf = rightBuffer

        for i in 0..<clampedCount {
            let idx = (start &+ i) & m
            dstLeft[i] = lBuf[idx]
            dstRight[i] = rBuf[idx]
        }
    }

    /// Clears the ring buffer to silence.
    public func reset() {
        leftBuffer.update(repeating: 0, count: capacity)
        rightBuffer.update(repeating: 0, count: capacity)
    }
}
