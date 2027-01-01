import AVFoundation
import MetalKit
import UIKit

/// What the shader is told each frame. Must match `Uniforms` in
/// Visualizer.metal: only floats, so there's no padding to get wrong.
struct VisualizerUniforms {
    var phase: Float = 0
    var viewAspect: Float = 1
    var fade: Float = 0
    var aspectA: Float = 1
    var aspectB: Float = 1
    var effectA: Float = 0
    var effectB: Float = 0
    var ageA: Float = 0
    var ageB: Float = 0
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    var beat: Float = 0
    var intensity: Float = 0
    var squares: Float = 0
    var squaresSeed: Float = 0
    var swirl: Float = 0
    var swirlBefore: Float = 0
    var swirlSeed: Float = 0
    var swirlDrift: Float = 0
    var swirlDirection: Float = 1
}

/// Draws the slideshow: listens to the audio tap, times the photos, and runs
/// the effects in Visualizer.metal.
@MainActor
final class VisualizerRenderer: NSObject, MTKViewDelegate {
    enum Failure: Error { case noGPU, noShaders }

    /// The effects draw to an offscreen texture, which the next frame reads
    /// back; a second pass puts it on the screen.
    struct Pipelines {
        static let offscreenFormat = MTLPixelFormat.rgba16Float
        static let screenFormat = MTLPixelFormat.bgra8Unorm

        let queue: MTLCommandQueue
        let effects: MTLRenderPipelineState
        let screen: MTLRenderPipelineState

        init(device: MTLDevice) throws {
            guard let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
                throw Failure.noShaders
            }
            func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "visualizerVertex")
                descriptor.fragmentFunction = library.makeFunction(name: fragment)
                guard descriptor.vertexFunction != nil, descriptor.fragmentFunction != nil else { throw Failure.noShaders }
                descriptor.colorAttachments[0].pixelFormat = format
                return try device.makeRenderPipelineState(descriptor: descriptor)
            }
            self.queue = queue
            effects = try pipeline("visualizerEffects", Self.offscreenFormat)
            screen = try pipeline("visualizerScreen", Self.screenFormat)
        }
    }

    private struct Slide {
        let texture: MTLTexture
        var effect: VisualizerEffect
        var age: Double = 0
        var squares = SquareShuffle()
        var swirl = EchoSwirl()

        /// Whether its effect has put the photo back as it was, so the next
        /// one can come.
        var isSettled: Bool {
            switch effect {
            case .squares: squares.isWhole
            case .echoes: swirl.isFinished
            default: true
            }
        }

        var aspect: Float { Float(texture.width) / Float(max(1, texture.height)) }
    }

    let device: MTLDevice
    private let pipelines: Pipelines
    private let player: Player
    private let settings: VisualizerSettings
    /// Gets the next picture; nil if there's none to be had just now.
    private let nextPicture: () async -> CGImage?

    private var current: Slide
    private var next: Slide?
    private var loading = false
    private var retryAt = 0.0

    private var motion = MusicMotion()
    private var clock = SlideClock()
    private var chosenEffect: VisualizerEffect
    private var lastFrame: Double?
    private var lastReading: UInt64 = 0
    private var latency = 0.0
    private var latencyCheckedAt = -Double.infinity

    /// The offscreen pair: one is drawn to while the other is read.
    private var offscreen: [MTLTexture] = []
    private var frame = 0

    /// Reduce Motion keeps the slideshow but calms it right down.
    private var intensity: Double { settings.intensity * (UIAccessibility.isReduceMotionEnabled ? 0.25 : 1) }

    init(player: Player, settings: VisualizerSettings, nextPicture: @escaping () async -> CGImage?) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.noGPU }
        self.device = device
        pipelines = try Pipelines(device: device)
        self.player = player
        self.settings = settings
        self.nextPicture = nextPicture
        chosenEffect = settings.effect
        current = Slide(texture: try Self.black(device), effect: settings.effect.forNextPhoto(after: .surprise))
        super.init()
    }

    /// What's on before the first photo has loaded.
    private static func black(_ device: MTLDevice) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw Failure.noGPU }
        var pixel: UInt32 = 0xFF00_0000
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 4)
        return texture
    }

    // MARK: - Each frame

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // The app carries on in the background to play music, but iOS stops
        // apps that use the GPU there.
        guard UIApplication.shared.applicationState != .background else { return }
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - (lastFrame ?? now))
        lastFrame = now

        listen(at: now)
        let beat = motion.advance(to: now, dt: dt, playing: player.isPlaying)
        followEffectSetting()
        turnPages(at: now, dt: dt, beat: beat)
        render(in: view)
    }

    private func listen(at now: Double) {
        if now - latencyCheckedAt > 1 {
            latencyCheckedAt = now
            latency = AVAudioSession.sharedInstance().outputLatency
        }
        let state = player.tapState
        let reading = state.bandReadings.load(ordering: .acquiring)
        guard reading != lastReading else { return }
        lastReading = reading
        motion.hear(state.currentBands, at: now, latency: latency)
    }

    /// A newly picked effect shows at once, not at the next photo.
    private func followEffectSetting() {
        guard settings.effect != chosenEffect else { return }
        chosenEffect = settings.effect
        current.effect = chosenEffect.forNextPhoto(after: current.effect)
        next?.effect = chosenEffect.forNextPhoto(after: current.effect)
    }

    private func turnPages(at now: Double, dt: Double, beat: Bool) {
        if next == nil, !loading, now >= retryAt { loadNext() }
        // Sliding Squares puts the photo back together before the next one.
        if current.effect != .squares {
            if !current.squares.isWhole { current.squares = SquareShuffle() }
        } else if clock.hasStarted, clock.fade == 0 {
            current.squares.advance(by: dt, beat: beat, playing: player.isPlaying,
                                    moves: Int((intensity * Double(SquareShuffle.mostMoves)).rounded(.up)))
        }
        if current.effect != .echoes {
            if current.swirl.position != 0 || current.swirl.isFinished { current.swirl = EchoSwirl() }
        } else if clock.hasStarted, clock.fade == 0 {
            current.swirl.advance(by: dt, push: Double(0.6 * motion.bass.value + 0.4 * motion.beat),
                                  hold: Double(settings.secondsPerPhoto), strength: intensity, playing: player.isPlaying)
        }
        let event = clock.advance(by: dt, hold: Double(settings.secondsPerPhoto), beat: beat,
                                  playing: player.isPlaying, nextReady: next != nil && (current.isSettled || !clock.hasStarted))
        current.age += dt
        if clock.fade > 0 { next?.age += dt }
        if event == .fadeFinished, let arrived = next {
            current = arrived
            next = nil
        }
    }

    private func loadNext() {
        loading = true
        Task { [weak self, nextPicture, device] in
            var texture: MTLTexture?
            if let picture = await nextPicture() {
                texture = try? await MTKTextureLoader(device: device).newTexture(cgImage: picture, options: [
                    .SRGB: false,
                    .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
                    .textureStorageMode: NSNumber(value: MTLStorageMode.private.rawValue),
                ])
            }
            guard let self else { return }
            loading = false
            if let texture {
                next = Slide(texture: texture, effect: settings.effect.forNextPhoto(after: current.effect))
            } else {
                retryAt = CACurrentMediaTime() + 3
            }
        }
    }

    private func render(in view: MTKView) {
        let size = view.drawableSize
        guard size.width > 0, size.height > 0,
              let buffer = pipelines.queue.makeCommandBuffer(),
              prepareOffscreen(for: size, buffer: buffer) else { return }
        let target = offscreen[frame % 2], last = offscreen[(frame + 1) % 2]

        var uniforms = VisualizerUniforms()
        uniforms.phase = motion.phase
        uniforms.viewAspect = Float(size.width / size.height)
        uniforms.fade = next == nil ? 0 : Float(clock.fade)
        uniforms.aspectA = current.aspect
        uniforms.effectA = current.effect.shaderIndex
        uniforms.ageA = Float(current.age)
        uniforms.aspectB = next?.aspect ?? 1
        uniforms.effectB = next?.effect.shaderIndex ?? 0
        uniforms.ageB = Float(next?.age ?? 0)
        uniforms.bass = motion.bass.value
        uniforms.mid = motion.mid.value
        uniforms.treble = motion.treble.value
        uniforms.beat = motion.beat
        uniforms.intensity = Float(intensity)
        uniforms.squares = Float(current.squares.position)
        uniforms.squaresSeed = current.squares.seed
        uniforms.swirl = Float(current.swirl.position)
        uniforms.swirlBefore = Float(current.swirl.positionBefore)
        uniforms.swirlSeed = Float(current.swirl.seed)
        uniforms.swirlDrift = Float(current.swirl.drift)
        uniforms.swirlDirection = Float(current.swirl.direction)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let effects = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        effects.setRenderPipelineState(pipelines.effects)
        effects.setFragmentBytes(&uniforms, length: MemoryLayout<VisualizerUniforms>.stride, index: 0)
        effects.setFragmentTexture(current.texture, index: 0)
        effects.setFragmentTexture(next?.texture ?? current.texture, index: 1)
        effects.setFragmentTexture(last, index: 2)
        effects.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        effects.endEncoding()

        if let screenPass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
           let screen = buffer.makeRenderCommandEncoder(descriptor: screenPass) {
            screen.setRenderPipelineState(pipelines.screen)
            screen.setFragmentTexture(target, index: 0)
            screen.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            screen.endEncoding()
            buffer.present(drawable)
        }
        buffer.commit()
        frame += 1
    }

    /// Makes the offscreen pair, cleared to black, when the view's size is
    /// new. They're smaller than the screen: the effects are soft enough not
    /// to show it, and it saves battery.
    private func prepareOffscreen(for size: CGSize, buffer: MTLCommandBuffer) -> Bool {
        let scale = min(1, 1_600 / max(size.width, size.height))
        let width = max(1, Int(size.width * scale)), height = max(1, Int(size.height * scale))
        if let first = offscreen.first, first.width == width, first.height == height { return true }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Pipelines.offscreenFormat,
                                                                  width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        offscreen = (0..<2).compactMap { _ in device.makeTexture(descriptor: descriptor) }
        guard offscreen.count == 2 else {
            offscreen = []
            return false
        }
        for texture in offscreen {
            let clear = MTLRenderPassDescriptor()
            clear.colorAttachments[0].texture = texture
            clear.colorAttachments[0].loadAction = .clear
            clear.colorAttachments[0].storeAction = .store
            clear.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            buffer.makeRenderCommandEncoder(descriptor: clear)?.endEncoding()
        }
        return true
    }
}
