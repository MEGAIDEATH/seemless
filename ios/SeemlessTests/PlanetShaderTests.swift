import XCTest
import Metal
import SeemlessCore
@testable import Seemless

final class PlanetShaderTests: XCTestCase {
    /// The live planet is the still picture, at every moment of its round.
    func testLivePlanetIsTheDrawnOne() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), queue = try XCTUnwrap(device.makeCommandQueue())
        let library = try device.makeLibrary(source: PlanetShader.source, options: nil)
        let p = MTLRenderPipelineDescriptor()
        p.vertexFunction = library.makeFunction(name: "planet_vertex"); p.fragmentFunction = library.makeFunction(name: "planet_fragment")
        p.colorAttachments[0].pixelFormat = .rgba8Unorm
        let state = try device.makeRenderPipelineState(descriptor: p), side = 96
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: side, height: side, mipmapped: false)
        t.usage = [.renderTarget, .shaderRead]; t.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: t))

        func live(_ id: String, _ time: Float) throws -> [UInt8] {
            var look = PlanetShader.Look(MixCoverArt.look(id))
            look.more = SIMD4<Float>(look.more.x, look.more.y, time, Float(side))
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = target; d.colorAttachments[0].loadAction = .dontCare; d.colorAttachments[0].storeAction = .store
            let buffer = try XCTUnwrap(queue.makeCommandBuffer()), e = try XCTUnwrap(buffer.makeRenderCommandEncoder(descriptor: d))
            e.setRenderPipelineState(state)
            e.setFragmentBytes(&look, length: MemoryLayout<PlanetShader.Look>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding(); buffer.commit(); buffer.waitUntilCompleted()
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            target.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
            return bytes
        }
        func apart(_ a: [UInt8], _ b: [UInt8]) -> Double {
            var sum = 0
            for i in 0..<a.count { sum += abs(Int(a[i]) - Int(b[i])) }
            return Double(sum) / Double(a.count)
        }
        for id in SeemlessMix.allCases.map(\.rawValue) + [SeemlessMix.rotation, "daily", "onRepeat", "rediscover", "discoveries"] {
            let start = try live(id, 0), later = try live(id, 0.4)
            XCTAssertLessThan(apart(start, MixCoverArt.render(id, size: side, place: .page)), 2, id)
            XCTAssertLessThan(apart(later, MixCoverArt.render(id, size: side, place: .page, time: 0.4)), 2, id)
            XCTAssertGreaterThan(apart(start, later), 0.3, id)
        }
    }
}
