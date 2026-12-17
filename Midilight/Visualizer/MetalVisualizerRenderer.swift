import Foundation
import Metal
import MetalKit
import os

/// Dual-signal Metal visualizer engine driving all 11 built-in visualizers (2D fragment + true 3D procedural
/// wireframe, point-cloud, bokeh swarm, and depth-tested fur spheres) + runtime-compiled user `.metal` shaders.
@MainActor
public final class MetalVisualizerRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let defaultLibrary: MTLLibrary
    private let logger = Logger(subsystem: "com.midilight.app", category: "MetalVisualizer")

    private let ringBuffer: AudioRingBuffer
    private let spectrumAnalyzer: SpectrumAnalyzer
    private let midiState: MIDIStateBuffer
    private weak var scheduler: MIDIPlaybackScheduler?
    private weak var mtkView: MTKView?

    // Lazily cached render pipelines
    private var pipelineCache: [String: MTLRenderPipelineState] = [:]
    private var blitPipeline: MTLRenderPipelineState?
    private var crossfadePipeline: MTLRenderPipelineState?
    private var depthStencilState: MTLDepthStencilState?

    // Pre-allocated telemetry GPU resources (zero per-frame allocations)
    private let audioTexture: MTLTexture
    private let midiTexture: MTLTexture
    private let dummyBlackTexture: MTLTexture
    private let lookaheadBuffer: MTLBuffer
    private let maxLookaheadNotes = 512
    private var audioUploadBuffer = [Float](repeating: 0, count: 256 * 2)

    // Lazy offscreen ping-pong, crossfade, and 3D depth textures (released when idle/occluded)
    private var pingPongTextures: [MTLTexture] = []
    private var pingPongIndex: Int = 0
    private var crossfadeFromTexture: MTLTexture?
    private var crossfadeProgress: Float = 1.0
    private let crossfadeDuration: Float = 0.55
    private var offscreenSize: CGSize = .zero
    private var depthTexture: MTLTexture?
    private var depthSize: CGSize = .zero

    // State
    private var activePreset: VisualizerPreset = VisualizerPreset(name: "Piano Cascade")
    private var customShaderResolver: ((String) -> URL?)?

    private var elapsedTime: Float = 0
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var uniforms = VisualizerFrameUniforms()
    private var isPlaybackActive: Bool = false
    private var idleSettleTimer: Float = 0
    private var isWindowOccluded: Bool = false
    private var forceRenderFrames: Int = 4

    public init?(
        ringBuffer: AudioRingBuffer,
        midiState: MIDIStateBuffer,
        scheduler: MIDIPlaybackScheduler,
        sampleRate: Double = 44100.0
    ) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let lib = device.makeDefaultLibrary() else {
            return nil
        }
        self.device = device
        self.commandQueue = queue
        self.defaultLibrary = lib
        self.ringBuffer = ringBuffer
        self.spectrumAnalyzer = SpectrumAnalyzer(sampleRate: sampleRate)
        self.midiState = midiState
        self.scheduler = scheduler

        let audioDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: 256, height: 2, mipmapped: false)
        audioDesc.usage = [.shaderRead]
        guard let aTex = device.makeTexture(descriptor: audioDesc) else { return nil }
        self.audioTexture = aTex

        let midiDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: 88, height: 1, mipmapped: false)
        midiDesc.usage = [.shaderRead]
        guard let mTex = device.makeTexture(descriptor: midiDesc) else { return nil }
        self.midiTexture = mTex

        let dummyDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        dummyDesc.usage = [.shaderRead]
        guard let dTex = device.makeTexture(descriptor: dummyDesc) else { return nil }
        var blackPixel: UInt32 = 0xFF000000
        dTex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &blackPixel, bytesPerRow: 4)
        self.dummyBlackTexture = dTex

        let bufLen = MemoryLayout<LookaheadNoteGPU>.stride * 512
        guard let lBuf = device.makeBuffer(length: bufLen, options: .storageModeShared) else { return nil }
        self.lookaheadBuffer = lBuf

        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .less
        depthDesc.isDepthWriteEnabled = true
        self.depthStencilState = device.makeDepthStencilState(descriptor: depthDesc)

        super.init()
    }

    public func attach(to view: MTKView, customShaderResolver: @escaping (String) -> URL?) {
        self.mtkView = view
        self.customShaderResolver = customShaderResolver
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = self

        ensureUtilityPipelines(pixelFormat: view.colorPixelFormat)
        applyPreset(activePreset, crossfade: false)
    }

    // MARK: - Preset Switching & Lifecycle

    public func applyPreset(_ preset: VisualizerPreset, crossfade: Bool = true) {
        let shaderChanged = preset.shaderID != activePreset.shaderID
        activePreset = preset

        if let view = mtkView {
            _ = resolveOrCompilePipeline(for: preset.shaderID, pixelFormat: view.colorPixelFormat)
            if shaderChanged && !preset.usesFeedback {
                releaseOffscreenTextures()
            }
        }
        requestRedraw(frames: 6)
    }

    public func setPlaybackActive(_ active: Bool) {
        isPlaybackActive = active
        if active {
            idleSettleTimer = 0
            resumeIfVisible()
        } else {
            idleSettleTimer = 1.5
        }
    }

    public func setWindowOccluded(_ occluded: Bool) {
        isWindowOccluded = occluded
        if occluded {
            mtkView?.isPaused = true
            releaseOffscreenTextures()
            releaseDepthTexture()
        } else {
            resumeIfVisible()
            requestRedraw(frames: 4)
        }
    }

    public func requestRedraw(frames: Int = 3) {
        forceRenderFrames = max(forceRenderFrames, frames)
        if !isWindowOccluded {
            mtkView?.isPaused = false
        }
    }

    private func resumeIfVisible() {
        guard !isWindowOccluded else { return }
        lastFrameTimestamp = 0
        mtkView?.isPaused = false
    }

    // MARK: - Pipeline Compilation (Lazy)

    private func ensureUtilityPipelines(pixelFormat: MTLPixelFormat) {
        if blitPipeline == nil {
            blitPipeline = makeFullscreenPipeline(library: defaultLibrary, fragmentName: "fs_blit", pixelFormat: pixelFormat)
        }
        if crossfadePipeline == nil {
            crossfadePipeline = makeFullscreenPipeline(library: defaultLibrary, fragmentName: "fs_crossfade", pixelFormat: pixelFormat)
        }
    }

    private func resolveOrCompilePipeline(for shaderID: String, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let cached = pipelineCache[shaderID] {
            return cached
        }

        var compiled: MTLRenderPipelineState?
        switch shaderID {
        // 2D Fullscreen Fragment Shaders
        case "piano_cascade":
            compiled = makeFullscreenPipeline(library: defaultLibrary, fragmentName: "fs_piano_cascade", pixelFormat: pixelFormat)
        case "studio_oscilloscope":
            compiled = makeFullscreenPipeline(library: defaultLibrary, fragmentName: "fs_studio_oscilloscope", pixelFormat: pixelFormat)
        case "radial_spectrum":
            compiled = makeFullscreenPipeline(library: defaultLibrary, fragmentName: "fs_radial_spectrum", pixelFormat: pixelFormat)

        // 3D Procedural Geometry Shaders
        case "spiral_vortex":
            compiled = makeGeometryPipeline(vertexName: "vs_spiral_vortex", fragmentName: "fs_soft_point", pixelFormat: pixelFormat, additive: true, usesDepth: false)
        case "emerald_wave":
            compiled = makeGeometryPipeline(vertexName: "vs_emerald_wave", fragmentName: "fs_soft_point", pixelFormat: pixelFormat, additive: false, usesDepth: false)
        case "pastel_bokeh":
            compiled = makeGeometryPipeline(vertexName: "vs_bokeh_quad", fragmentName: "fs_bokeh_quad", pixelFormat: pixelFormat, additive: true, usesDepth: false)
        case "pastel_fur_sphere":
            compiled = makeGeometryPipeline(vertexName: "vs_fur_sphere", fragmentName: "fs_colored_line", pixelFormat: pixelFormat, additive: false, usesDepth: true)

        default:
            // User-imported custom `.metal` fragment shader
            if let shaderURL = customShaderResolver?(shaderID),
               let source = try? String(contentsOf: shaderURL, encoding: .utf8) {
                do {
                    let customLib = try device.makeLibrary(source: source, options: nil)
                    if let fragName = customLib.functionNames.first(where: { customLib.makeFunction(name: $0)?.functionType == .fragment }) {
                        compiled = makeFullscreenPipeline(library: customLib, fragmentName: fragName, pixelFormat: pixelFormat)
                    }
                } catch {
                    logger.error("Custom Metal shader '\(shaderID)' compile error: \(error.localizedDescription)")
                }
            }
        }

        if let pso = compiled {
            pipelineCache[shaderID] = pso
            return pso
        }
        if shaderID != "piano_cascade" {
            return resolveOrCompilePipeline(for: "piano_cascade", pixelFormat: pixelFormat)
        }
        return nil
    }

    private func makeFullscreenPipeline(library: MTLLibrary, fragmentName: String, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard let vs = defaultLibrary.makeFunction(name: "vs_fullscreen"),
              let fs = library.makeFunction(name: fragmentName) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        desc.colorAttachments[0].pixelFormat = pixelFormat
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    private func makeGeometryPipeline(
        vertexName: String,
        fragmentName: String,
        pixelFormat: MTLPixelFormat,
        additive: Bool,
        usesDepth: Bool
    ) -> MTLRenderPipelineState? {
        guard let vs = defaultLibrary.makeFunction(name: vertexName),
              let fs = defaultLibrary.makeFunction(name: fragmentName) else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        let att = desc.colorAttachments[0]!
        att.pixelFormat = pixelFormat
        att.isBlendingEnabled = true
        att.rgbBlendOperation = .add
        att.alphaBlendOperation = .add
        if additive {
            att.sourceRGBBlendFactor = .one
            att.destinationRGBBlendFactor = .one
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .one
        } else {
            att.sourceRGBBlendFactor = .sourceAlpha
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        if usesDepth {
            desc.depthAttachmentPixelFormat = .depth32Float
        }
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    // MARK: - Offscreen & Depth Texture Lifecycle

    private func ensureDepthTexture(size: CGSize) -> MTLTexture? {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        if let existing = depthTexture, Int(depthSize.width) == w && Int(depthSize.height) == h {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .private
        depthTexture = device.makeTexture(descriptor: desc)
        depthSize = CGSize(width: w, height: h)
        return depthTexture
    }

    private func releaseDepthTexture() {
        depthTexture = nil
        depthSize = .zero
    }

    private func ensureOffscreenTextures(size: CGSize, pixelFormat: MTLPixelFormat) {
        let w = max(1, Int(size.width))
        let h = max(1, Int(size.height))
        if pingPongTextures.count == 2 && Int(offscreenSize.width) == w && Int(offscreenSize.height) == h {
            return
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let t0 = device.makeTexture(descriptor: desc),
              let t1 = device.makeTexture(descriptor: desc) else { return }
        pingPongTextures = [t0, t1]
        pingPongIndex = 0
        offscreenSize = CGSize(width: w, height: h)
    }

    private func releaseOffscreenTextures() {
        pingPongTextures.removeAll()
        crossfadeFromTexture = nil
        offscreenSize = .zero
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestRedraw(frames: 3)
    }

    public func draw(in view: MTKView) {
        guard !isWindowOccluded,
              let drawable = view.currentDrawable,
              let renderPassDesc = view.currentRenderPassDescriptor,
              let pipeline = resolveOrCompilePipeline(for: activePreset.shaderID, pixelFormat: view.colorPixelFormat),
              let cmdBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let now = CACurrentMediaTime()
        let dt: Float = lastFrameTimestamp > 0 ? Float(min(0.05, max(0.001, now - lastFrameTimestamp))) : (1.0 / 60.0)
        lastFrameTimestamp = now
        elapsedTime += dt

        // 1. Update audio + MIDI telemetry (zero allocations)
        spectrumAnalyzer.analyze(from: ringBuffer, deltaTime: dt)
        let midiStillActive = midiState.stepFrame(deltaTime: dt)

        for i in 0..<256 {
            let bin = (i * SpectrumAnalyzer.spectrumBins) / 256
            audioUploadBuffer[i] = spectrumAnalyzer.spectrum64[bin]
            audioUploadBuffer[256 + i] = spectrumAnalyzer.waveform256[i]
        }
        audioUploadBuffer.withUnsafeBytes { raw in
            audioTexture.replace(
                region: MTLRegionMake2D(0, 0, 256, 2),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: 256 * MemoryLayout<Float>.stride
            )
        }
        midiState.keyEnergy.withUnsafeBytes { raw in
            midiTexture.replace(
                region: MTLRegionMake2D(0, 0, 88, 1),
                mipmapLevel: 0,
                withBytes: raw.baseAddress!,
                bytesPerRow: 88 * MemoryLayout<Float>.stride
            )
        }

        var lookaheadCount = 0
        if activePreset.shaderID == "piano_cascade", let sched = scheduler {
            let ptr = lookaheadBuffer.contents().bindMemory(to: LookaheadNoteGPU.self, capacity: maxLookaheadNotes)
            lookaheadCount = sched.copyLookaheadNotes(windowSeconds: 3.0, maxCount: maxLookaheadNotes) { idx, offset, dur, pitch, vel, isBlack in
                ptr[idx] = LookaheadNoteGPU(
                    startTimeOffset: offset,
                    duration: dur,
                    midiPitch: Float(pitch),
                    velocity: Float(vel) / 127.0,
                    isBlackKey: isBlack ? 1.0 : 0.0
                )
            }
        }

        // Populate uniforms
        let pri = HexColorParser.simd3(from: activePreset.primaryColor)
        let sec = HexColorParser.simd3(from: activePreset.secondaryColor)
        let acc = HexColorParser.simd3(from: activePreset.accentColor)
        uniforms.time = elapsedTime
        uniforms.deltaTime = dt
        uniforms.resolution = SIMD2<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height))
        uniforms.rmsEnergy = spectrumAnalyzer.rmsEnergy
        uniforms.bassEnergy = spectrumAnalyzer.bassEnergy
        uniforms.midEnergy = spectrumAnalyzer.midEnergy
        uniforms.trebleEnergy = spectrumAnalyzer.trebleEnergy
        uniforms.onsetImpulse = midiState.onsetImpulse
        uniforms.sustainAmount = midiState.sustainAmount
        uniforms.pitchCentroid = midiState.pitchCentroid
        uniforms.crossfadeAlpha = 1.0
        uniforms.primaryColor = SIMD4<Float>(pri, 1.0)
        uniforms.secondaryColor = SIMD4<Float>(sec, 1.0)
        uniforms.accentColor = SIMD4<Float>(acc, 1.0)
        uniforms.feedbackDecay = activePreset.feedbackDecay
        uniforms.motionSpeed = activePreset.motionSpeed
        uniforms.audioSensitivity = activePreset.audioSensitivity
        uniforms.midiSensitivity = activePreset.midiSensitivity
        uniforms.sustainGlow = activePreset.sustainGlow
        uniforms.lookaheadNoteCount = UInt32(lookaheadCount)
        uniforms.isPlaying = isPlaybackActive ? 1 : 0
        uniforms.presetIndex = (activePreset.shaderID == "pastel_bokeh" || activePreset.shaderID == "pastel_fur_sphere") ? 1 : 0

        // Configure clear color & optional 3D depth attachment
        let shaderID = activePreset.shaderID
        if shaderID == "emerald_wave" {
            renderPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0.012, green: 0.085, blue: 0.050, alpha: 1.0)
        } else {
            renderPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        }
        renderPassDesc.colorAttachments[0].loadAction = .clear

        let needsDepth = (shaderID == "pastel_fur_sphere")
        if needsDepth, let dTex = ensureDepthTexture(size: view.drawableSize) {
            renderPassDesc.depthAttachment.texture = dTex
            renderPassDesc.depthAttachment.loadAction = .clear
            renderPassDesc.depthAttachment.clearDepth = 1.0
            renderPassDesc.depthAttachment.storeAction = .dontCare
        } else {
            renderPassDesc.depthAttachment.texture = nil
            if depthTexture != nil { releaseDepthTexture() }
        }

        // Encode draw call(s)
        if let enc = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) {
            switch shaderID {
            case "spiral_vortex", "emerald_wave":
                enc.setRenderPipelineState(pipeline)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<VisualizerFrameUniforms>.stride, index: 0)
                enc.setVertexTexture(audioTexture, index: 0)
                enc.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 220 * 220)

            case "pastel_bokeh":
                enc.setRenderPipelineState(pipeline)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<VisualizerFrameUniforms>.stride, index: 0)
                enc.setVertexTexture(audioTexture, index: 0)
                enc.setVertexTexture(midiTexture, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: 280)

            case "pastel_fur_sphere":
                if let ds = depthStencilState {
                    enc.setDepthStencilState(ds)
                }
                enc.setRenderPipelineState(pipeline)
                enc.setVertexBytes(&uniforms, length: MemoryLayout<VisualizerFrameUniforms>.stride, index: 0)
                enc.setVertexTexture(audioTexture, index: 0)
                enc.setVertexTexture(midiTexture, index: 1)
                // Ultra-refined 260x180 connected triangulated 3D fur-wave sphere (280,800 vertices)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 260 * 180 * 6)

            default:
                // Fullscreen fragment shaders: Piano Cascade, Studio Oscilloscope, Radial Spectrum, Custom .metal
                if activePreset.usesFeedback, let blitPSO = blitPipeline {
                    enc.endEncoding()
                    ensureOffscreenTextures(size: view.drawableSize, pixelFormat: view.colorPixelFormat)
                    if pingPongTextures.count == 2 {
                        let prevTex = pingPongTextures[pingPongIndex]
                        let nextIndex = 1 - pingPongIndex
                        let currTex = pingPongTextures[nextIndex]

                        let offPass = MTLRenderPassDescriptor()
                        offPass.colorAttachments[0].texture = currTex
                        offPass.colorAttachments[0].loadAction = .dontCare
                        offPass.colorAttachments[0].storeAction = .store
                        if let offEnc = cmdBuffer.makeRenderCommandEncoder(descriptor: offPass) {
                            offEnc.setRenderPipelineState(pipeline)
                            offEnc.setFragmentBytes(&uniforms, length: MemoryLayout<VisualizerFrameUniforms>.stride, index: 0)
                            offEnc.setFragmentBuffer(lookaheadBuffer, offset: 0, index: 1)
                            offEnc.setFragmentTexture(audioTexture, index: 0)
                            offEnc.setFragmentTexture(midiTexture, index: 1)
                            offEnc.setFragmentTexture(prevTex, index: 2)
                            offEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                            offEnc.endEncoding()
                        }
                        if let presentEnc = cmdBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) {
                            presentEnc.setRenderPipelineState(blitPSO)
                            presentEnc.setFragmentTexture(currTex, index: 0)
                            presentEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                            presentEnc.endEncoding()
                        }
                        pingPongIndex = nextIndex
                    }
                    cmdBuffer.present(drawable)
                    cmdBuffer.commit()
                    finishFrameIdleCheck(view: view, dt: dt, midiStillActive: midiStillActive)
                    return
                } else {
                    enc.setRenderPipelineState(pipeline)
                    enc.setFragmentBytes(&uniforms, length: MemoryLayout<VisualizerFrameUniforms>.stride, index: 0)
                    enc.setFragmentBuffer(lookaheadBuffer, offset: 0, index: 1)
                    enc.setFragmentTexture(audioTexture, index: 0)
                    enc.setFragmentTexture(midiTexture, index: 1)
                    enc.setFragmentTexture(dummyBlackTexture, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
            }
            enc.endEncoding()
        }

        cmdBuffer.present(drawable)
        cmdBuffer.commit()
        finishFrameIdleCheck(view: view, dt: dt, midiStillActive: midiStillActive)
    }

    private func finishFrameIdleCheck(view: MTKView, dt: Float, midiStillActive: Bool) {
        if forceRenderFrames > 0 { forceRenderFrames -= 1 }
        if !isPlaybackActive && forceRenderFrames == 0 {
            if !midiStillActive && spectrumAnalyzer.rmsEnergy < 0.005 {
                idleSettleTimer -= dt
                if idleSettleTimer <= 0 {
                    view.isPaused = true
                    releaseOffscreenTextures()
                    releaseDepthTexture()
                }
            }
        }
    }
}
