import SwiftUI
import AVFoundation
import MetalKit

/// Where the melting artwork is shown. Both are on until the user turns them off.
enum Melt {
    static let pagesKey = "melt.pages", playerKey = "melt.player"

    /// Builds the shaders ahead, so that the first mix moves as soon as its page is there.
    static func prepare() { Task.detached(priority: .utility) { _ = MeltRenderer.shared } }
}

/// A cover, still or moving, at the top, and below it the cover's lower edge drawn out over the rest of the area, softer
/// and softer. The idea is described at rit3zh.dev ("Animated Apple Music artwork"); the shader is Seemless's own.
struct MeltCanvas: UIViewRepresentable {
    let image: UIImage?
    var clip: URL? = nil
    /// A mix whose planet goes round, drawn live in place of a clip.
    var planet: String? = nil
    /// Height of the cover itself, in points, from the top.
    let hero: CGFloat
    var playing = true

    static let isSupported = MeltRenderer.shared != nil

    func makeUIView(context: Context) -> MeltView { MeltView() }
    func updateUIView(_ v: MeltView, context: Context) { v.hero = hero; v.show(image: image, clip: clip); v.show(planet: planet); v.wants = playing }
    static func dismantleUIView(_ v: MeltView, coordinator: ()) { v.show(image: nil, clip: nil); v.show(planet: nil) }
}

private final class MeltRenderer {
    static let shared = MeltRenderer()
    let device: MTLDevice, queue: MTLCommandQueue, pipeline: MTLRenderPipelineState
    /// Nil only if the shader could not be built; the planet then stands still.
    let planets: MTLRenderPipelineState?
    var cache: CVMetalTextureCache?

    /// `seam`: how far down the cover the drawing out begins. The curve leaves the seam at the cover's own scale, so there is no edge.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;
    struct Corner { float4 at [[position]]; float2 uv; };
    struct Shape { float height; float hero; float seam; float blur; float width; float2 fit; };
    vertex Corner melt_vertex(uint i [[vertex_id]]) {
        float2 p = float2((i << 1) & 2, i & 2);
        Corner c; c.at = float4(p * float2(2, -2) + float2(-1, 1), 0, 1); c.uv = p; return c;
    }
    fragment float4 melt_fragment(Corner in [[stage_in]], texture2d<float> cover [[texture(0)]], constant Shape &s [[buffer(0)]]) {
        constexpr sampler smp(filter::linear, address::clamp_to_edge);
        // a clip of another shape than the cover fills the cover's place and is not squeezed
        #define AT(p) (((p) - 0.5) * s.fit + 0.5)
        float y = in.uv.y * s.height, start = s.hero * s.seam;
        if (y <= start || s.height <= s.hero) return float4(cover.sample(smp, AT(float2(in.uv.x, min(y / s.hero, 1.0)))).rgb, 1);
        float depth = (y - start) / (s.height - start);
        float power = max((s.height - start) / (s.hero - start), 1.0);
        float v = s.seam + (1 - s.seam) * (1 - pow(1 - depth, power));
        float radius = s.blur * smoothstep(0.0, 1.0, depth);
        float turn = fract(sin(dot(in.at.xy, float2(12.9898, 78.233))) * 43758.5453) * 6.2832;
        float3 sum = float3(0); float total = 0;
        for (int i = 0; i < 16; i++) {
            float r = sqrt((float(i) + 0.5) / 16.0), a = turn + float(i) * 2.39996, w = 1.0 - 0.5 * r;
            float2 o = float2(cos(a), sin(a)) * r * radius;
            sum += w * cover.sample(smp, AT(float2(in.uv.x + o.x / s.width, clamp(v + o.y / s.hero, 0.0, 1.0)))).rgb; total += w;
        }
        return float4(sum / total, 1);
    }
    """
    struct Shape { var height: Float, hero: Float, seam: Float, blur: Float, width: Float; var fit: SIMD2<Float> }

    private init?() {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let lib = try? d.makeLibrary(source: Self.source, options: nil) else { return nil }
        let p = MTLRenderPipelineDescriptor()
        p.vertexFunction = lib.makeFunction(name: "melt_vertex"); p.fragmentFunction = lib.makeFunction(name: "melt_fragment")
        p.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let s = try? d.makeRenderPipelineState(descriptor: p) else { return nil }
        let o = MTLRenderPipelineDescriptor()
        if let own = try? d.makeLibrary(source: PlanetShader.source, options: nil) {
            o.vertexFunction = own.makeFunction(name: "planet_vertex"); o.fragmentFunction = own.makeFunction(name: "planet_fragment")
        }
        o.colorAttachments[0].pixelFormat = .bgra8Unorm
        planets = o.vertexFunction != nil && o.fragmentFunction != nil ? (try? d.makeRenderPipelineState(descriptor: o)) : nil
        device = d; queue = q; pipeline = s
        CVMetalTextureCacheCreate(nil, nil, d, nil, &cache)
    }

    /// The square a planet is drawn into before it melts like any other cover.
    func canvas() -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 900, height: 900, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Drawn into plain BGRA first: pictures come in many layouts.
    func texture(_ image: UIImage) -> MTLTexture? {
        guard let cg = image.cgImage, cg.width > 0, cg.height > 0 else { return nil }
        let k = min(1, 1400 / CGFloat(max(cg.width, cg.height))), w = max(1, Int(CGFloat(cg.width) * k)), h = max(1, Int(CGFloat(cg.height) * k))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        guard let data = c.data, let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: c.bytesPerRow)
        return t
    }
}

final class MeltView: MTKView, MTKViewDelegate {
    var hero: CGFloat = 0 { didSet { if hero != oldValue { setNeedsDisplay() } } }
    var wants = false { didSet { if wants != oldValue { go() } } }
    private var picture: UIImage?, still: MTLTexture?, frame_: CVMetalTexture?, moving: MTLTexture?
    private(set) var clip: URL?
    private var planet: String?, look: PlanetShader.Look?, world: MTLTexture?, began: CFTimeInterval = 0
    private var player: AVPlayer?, output: AVPlayerItemVideoOutput?, end: NSObjectProtocol?

    init() {
        super.init(frame: .zero, device: MeltRenderer.shared?.device)
        colorPixelFormat = .bgra8Unorm; framebufferOnly = true; isOpaque = true
        isPaused = true; enableSetNeedsDisplay = true; preferredFramesPerSecond = 30
        isUserInteractionEnabled = false; delegate = self
        // sharp at 2x; the lower part is soft anyway
        contentScaleFactor = min(UIScreen.main.scale, 2)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal); setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }
    required init(coder: NSCoder) { fatalError("not used") }
    deinit { if let end { NotificationCenter.default.removeObserver(end) } }

    func show(image: UIImage?, clip url: URL?) {
        if image !== picture { picture = image; still = image.flatMap { MeltRenderer.shared?.texture($0) }; setNeedsDisplay() }
        guard url != clip else { return }
        clip = url
        player?.pause(); player = nil; output = nil; moving = nil; frame_ = nil
        if let end { NotificationCenter.default.removeObserver(end) }; end = nil
        if let url {
            let item = AVPlayerItem(url: url), out = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true])
            item.add(out)
            let p = AVPlayer(playerItem: item)
            // it has no sound and must never touch the music
            p.isMuted = true; p.allowsExternalPlayback = false; p.preventsDisplaySleepDuringVideoPlayback = false; p.actionAtItemEnd = .none
            end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak p] _ in p?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) }
            player = p; output = out
        }
        setNeedsDisplay(); go()
    }

    /// The round starts at the still picture, so it sets off without a jump.
    func show(planet id: String?) {
        guard id != planet else { return }
        planet = id
        look = id.map { PlanetShader.Look(MixCoverArt.look($0)) }
        world = id != nil && MeltRenderer.shared?.planets != nil ? MeltRenderer.shared?.canvas() : nil
        began = CACurrentMediaTime()
        setNeedsDisplay(); go()
    }

    override func didMoveToWindow() { super.didMoveToWindow(); go() }
    private func go() {
        let on = (player != nil || world != nil) && wants && window != nil
        enableSetNeedsDisplay = !on; isPaused = !on
        if on { player?.play() } else { player?.pause(); setNeedsDisplay() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { setNeedsDisplay() }
    func draw(in view: MTKView) {
        guard let r = MeltRenderer.shared, bounds.height > 0, hero > 0 else { return }
        var fresh = false
        if let output, let cache = r.cache {
            let t = output.itemTime(forHostTime: CACurrentMediaTime())
            if output.hasNewPixelBuffer(forItemTime: t), let b = output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil) {
                var made: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, nil, .bgra8Unorm, CVPixelBufferGetWidth(b), CVPixelBufferGetHeight(b), 0, &made)
                if let made, let x = CVMetalTextureGetTexture(made) { frame_ = made; moving = x; fresh = true }
            }
        }
        // nothing changed since the last picture
        if !isPaused, !fresh, moving != nil, world == nil { return }
        guard let texture = world ?? moving ?? still, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let buffer = r.queue.makeCommandBuffer(), drawWorld(r, buffer), let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let place = Float(bounds.width / hero), own = Float(texture.width) / Float(max(texture.height, 1))
        let fit = own > place ? SIMD2<Float>(place / own, 1) : SIMD2<Float>(1, own / place)
        var shape = MeltRenderer.Shape(height: Float(bounds.height), hero: Float(hero), seam: 0.86, blur: 26, width: Float(bounds.width), fit: fit)
        e.setRenderPipelineState(r.pipeline)
        e.setFragmentTexture(texture, index: 0)
        e.setFragmentBytes(&shape, length: MemoryLayout<MeltRenderer.Shape>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        let keep = frame_
        buffer.addCompletedHandler { _ in _ = keep }
        buffer.present(drawable); buffer.commit()
    }

    /// False only if the planet could not be drawn into its square.
    private func drawWorld(_ r: MeltRenderer, _ buffer: MTLCommandBuffer) -> Bool {
        guard let world, let planets = r.planets, var look else { return true }
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = world; d.colorAttachments[0].loadAction = .dontCare; d.colorAttachments[0].storeAction = .store
        guard let e = buffer.makeRenderCommandEncoder(descriptor: d) else { return false }
        let turns: Double = (CACurrentMediaTime() - began) / MixCoverArt.round
        let part: Double = turns - turns.rounded(.down)
        look.more = SIMD4<Float>(look.more.x, look.more.y, Float(part), Float(world.width))
        e.setRenderPipelineState(planets)
        e.setFragmentBytes(&look, length: MemoryLayout<PlanetShader.Look>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        return true
    }
}
