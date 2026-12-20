import Foundation
import Metal
import MetalKit
import ImageIO
import Core

/// Must match `Uniforms` in Shaders.metal.
private struct Uniforms {
    var center: SIMD2<Float>
    var scale: SIMD2<Float>
    var world: SIMD2<Float>
    var pixel: Float
    var pad: Float = 0
}

/// Draws the world with Metal: the biome floor (one texture) + every shape in one instanced draw.
/// Reads the simulation, never changes it. Before each frame it calls `onFrame` — that's where the
/// app advances the simulation (same thread, so drawing never sees a half-updated world).
public final class Renderer: NSObject, MTKViewDelegate {
    public let device: MTLDevice
    public var camera = Camera()
    public var options: DrawOptions {
        get { scene.options }
        set { scene.options = newValue }
    }
    /// Called at the start of every frame, before the scene is read from the simulation.
    /// With a simulation thread: take its lock here (and release it in `afterBuild`).
    public var onFrame: (() -> Void)?
    /// Called right after the scene was built (the simulation isn't read any more this frame).
    public var afterBuild: (() -> Void)?
    /// View size (points) of the last frame — for the minimap's viewport rectangle.
    public private(set) var viewSize = CGSize(width: 1, height: 1)
    /// Shapes drawn in the last frame (for the HUD).
    public private(set) var shapeCount = 0

    private let queue: MTLCommandQueue
    private let shapePipeline: MTLRenderPipelineState
    private let floorPipeline: MTLRenderPipelineState
    private var floor: MTLTexture
    private var simulation: Simulation
    private let scene = SceneBuilder()
    /// Triple buffering: the CPU fills one buffer while the GPU still reads the previous ones.
    private static let inFlight = 3
    private var buffers: [MTLBuffer?] = Array(repeating: nil, count: Renderer.inFlight)
    private var bufferIndex = 0
    private let semaphore = DispatchSemaphore(value: Renderer.inFlight)
    private var needsFit = true

    /// Debug: save frame number `snapshotFrame` to this PNG (env EVO_SNAPSHOT, EVO_SNAPSHOT_FRAME).
    public var snapshotURL: URL?
    public var snapshotFrame = 120
    private var frameNumber = 0

    public init?(view: MTKView, simulation: Simulation) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.simulation = simulation

        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0.07, green: 0.09, blue: 0.11, alpha: 1)
        view.preferredFramesPerSecond = 60
        view.framebufferOnly = false // allows reading frames back (debug snapshots)

        do {
            let library = try Renderer.loadLibrary(device: device)
            shapePipeline = try Renderer.pipeline(device, library, "shapeVertex", "shapeFragment", view.colorPixelFormat)
            floorPipeline = try Renderer.pipeline(device, library, "floorVertex", "floorFragment", view.colorPixelFormat)
        } catch {
            print("Renderer: \(error)")
            return nil
        }
        floor = Renderer.makeFloor(device, simulation.map)
        super.init()
        view.delegate = self
    }

    /// Swap in another simulation (new world, loaded save).
    public func setSimulation(_ sim: Simulation) {
        simulation = sim
        floor = Renderer.makeFloor(device, sim.map)
        needsFit = true
    }

    public func fit(_ view: MTKView) {
        camera.fit(world: SIMD2(simulation.width, simulation.height), view: view.bounds.size)
    }

    private static func pipeline(_ device: MTLDevice, _ library: MTLLibrary, _ vertex: String, _ fragment: String,
                                 _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: vertex)
        desc.fragmentFunction = library.makeFunction(name: fragment)
        let att = desc.colorAttachments[0]!
        att.pixelFormat = format
        // Premultiplied alpha
        att.isBlendingEnabled = true
        att.sourceRGBBlendFactor = .one
        att.sourceAlphaBlendFactor = .one
        att.destinationRGBBlendFactor = .oneMinusSourceAlpha
        att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    /// Shaders ship as source and are compiled at startup: works the same from Xcode and `swift build`.
    private static func loadLibrary(device: MTLDevice) throws -> MTLLibrary {
        guard let url = Bundle.module.url(forResource: "Shaders", withExtension: nil)?
            .appendingPathComponent("Shaders.metal") else {
            throw NSError(domain: "Renderer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Shaders.metal not found"])
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        return try device.makeLibrary(source: source, options: nil)
    }

    /// The biome map as a texture: one texel per map cell, with a subtle per-cell texture.
    private static func makeFloor(_ device: MTLDevice, _ map: BiomeMap) -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: map.cols, height: map.rows, mipmapped: false)
        desc.usage = .shaderRead
        let tex = device.makeTexture(descriptor: desc)!
        var pixels = [UInt8](repeating: 255, count: map.cols * map.rows * 4)
        let colors = BIOMES.map { $0.color * 255 }
        for i in 0 ..< map.cols * map.rows {
            let c = colors[Int(map.biome[i])]
            let jitter = Float((UInt32(truncatingIfNeeded: i) &* 2_654_435_761) >> 24) / 255 * 10 - 5
            pixels[i * 4] = UInt8(max(0, min(255, c.x + jitter)))
            pixels[i * 4 + 1] = UInt8(max(0, min(255, c.y + jitter)))
            pixels[i * 4 + 2] = UInt8(max(0, min(255, c.z + jitter)))
        }
        tex.replace(region: MTLRegionMake2D(0, 0, map.cols, map.rows), mipmapLevel: 0, withBytes: pixels, bytesPerRow: map.cols * 4)
        return tex
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if needsFit { fit(view) }
    }

    public func draw(in view: MTKView) {
        if needsFit && view.bounds.width > 0 {
            fit(view)
            needsFit = false
        }
        let viewSize = view.bounds.size
        self.viewSize = viewSize
        onFrame?()
        scene.build(simulation, visible: camera.visible(view: viewSize), zoom: camera.zoom)
        let world = SIMD2(simulation.width, simulation.height)
        afterBuild?()
        shapeCount = scene.shapes.count

        semaphore.wait()
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            semaphore.signal()
            return
        }
        let sem = semaphore
        commands.addCompletedHandler { _ in sem.signal() }

        let zoom = camera.zoom
        var u = Uniforms(
            center: camera.center,
            scale: SIMD2(2 * zoom / Float(viewSize.width), -2 * zoom / Float(viewSize.height)),
            world: world,
            // world units per physical pixel (Retina: 2 pixels per point)
            pixel: 1 / (zoom * Float(view.window?.backingScaleFactor ?? 2))
        )

        encoder.setRenderPipelineState(floorPipeline)
        encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentTexture(floor, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        let count = scene.shapes.count
        if count > 0, let buffer = shapeBuffer(count) {
            scene.shapes.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            encoder.setRenderPipelineState(shapePipeline)
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }

        encoder.endEncoding()
        commands.present(drawable)
        frameNumber += 1
        if let url = snapshotURL, frameNumber == snapshotFrame {
            let texture = drawable.texture
            commands.addCompletedHandler { _ in Renderer.savePNG(texture, to: url) }
        }
        commands.commit()
    }

    private static func savePNG(_ texture: MTLTexture, to url: URL) {
        let w = texture.width, h = texture.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info.rawValue),
              let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        print("snapshot saved: \(url.path)")
    }

    /// Next buffer of the ring, grown (×1.5) when the scene doesn't fit.
    private func shapeBuffer(_ count: Int) -> MTLBuffer? {
        bufferIndex = (bufferIndex + 1) % Renderer.inFlight
        let bytes = count * MemoryLayout<Shape>.stride
        if let b = buffers[bufferIndex], b.length >= bytes { return b }
        let b = device.makeBuffer(length: bytes * 3 / 2, options: .storageModeShared)
        buffers[bufferIndex] = b
        return b
    }
}
